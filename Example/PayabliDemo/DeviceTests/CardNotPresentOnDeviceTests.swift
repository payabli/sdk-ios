@testable import PayabliDemo
@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// The card-not-present surface against a live paypoint on real hardware:
/// store a card, authorize against it, and void the authorization.
///
/// The card, the customer and the request shape are the app's own, from
/// `DebugPrefill.json`, `PayInDemoCustomer` and `PayInRequests`. A second set here
/// would be a second thing to keep true of the paypoint, and it was: a request
/// assembled separately went out with no customer at all and was refused.
///
/// These move money in the environment the run names. The void runs whatever the
/// authorization did, so a failure part way through leaves nothing standing.
@MainActor
final class CardNotPresentOnDeviceTests: XCTestCase {
    // Set in setUp, read by every test: the XCTest shape for a fixture that cannot
    // exist at init. Was accepted through the lint baseline until this line moved.
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var named: LiveTarget!

    override func setUp() async throws {
        try await super.setUp()
        named = try LiveEnvironment.named()
        LiveEnvironment.announce(named)
        _ = try await LiveEnvironment.requireAToken()
    }

    /// The rejection path against the real token endpoint: a credential the holder is
    /// told was refused, replaced through the provider, and the stale rejection that
    /// follows answered without asking the provider again.
    ///
    /// Moves no money. The refresh is what every other test here depends on and
    /// nothing else proves it ran, because the app launches holding a token that may
    /// still be valid.
    func testEARejectedTokenIsReplacedOnceAndReused() async throws {
        let calls = ProviderCalls()
        let config = try PayabliConfig(
            entryPoint: named.entry,
            environment: named.environment,

            tokenProvider: {
                await calls.increment()
                return try await Secrets.fetchAccessToken()
            }
        )
        let auth = PayabliAuth(
            config: config,
            telemetrySession: TelemetrySessionContext(
                sessionId: UUID().uuidString,
                entry: config.entryPoint,
                environment: config.environment.name
            )
        )

        let fresh = try await auth.invalidateAndRefresh(rejectedToken: "refused-by-the-service")
        XCTAssertFalse(fresh.isEmpty)
        XCTAssertNotEqual(fresh, "refused-by-the-service")
        let held = try await auth.currentAccessToken()
        XCTAssertEqual(held, fresh, "the minted token should be the one held")

        // The staggered 401: names a token that has already rotated.
        let again = try await auth.invalidateAndRefresh(rejectedToken: "refused-by-the-service")
        XCTAssertEqual(again, fresh)
        let total = await calls.value
        XCTAssertEqual(total, 1, "the stale rejection should not have called the provider")

        LiveEnvironment.report("PAYABLI_REFRESH env=\(named.name) providerCalls=\(total)")
    }

    /// The test card, from the file the app prefills its form from.
    private func card() throws -> PayabliPayInCardData {
        let values = try XCTUnwrap(DebugPrefill.values, "DebugPrefill.json is not in the bundle")
        let expiry = try XCTUnwrap(values.cardExpiration).split(separator: "/")
        let month = try XCTUnwrap(expiry.first.flatMap { Int($0) }, "cardExpiration is not MM/YY")
        let year = try XCTUnwrap(expiry.last.flatMap { Int($0) }, "cardExpiration is not MM/YY")
        return PayabliPayInCardData(
            cardNumber: try XCTUnwrap(values.cardNumber).filter(\.isNumber),
            expiryMonth: month,
            expiryYear: 2000 + year,
            securityCode: try XCTUnwrap(values.cardSecurityCode),
            holderName: QAIdentity.current.holderName,
            postalCode: try XCTUnwrap(values.cardPostalCode)
        )
    }

    private func makeFlow() throws -> PayabliPayIn {
        PayabliPayIn(session: try makeSession())
    }

    private func makeSession() throws -> PayabliSession {
        PayabliSession(config: try PayabliConfig(
            entryPoint: named.entry,
            environment: named.environment,

            tokenProvider: { try await Secrets.fetchPaymentMethodAccessToken() }
        ), wiring: .production, sink: SdkStateSink(), predecessor: nil)
    }

    /// The request the app's capture screen builds, with this run's card in it.
    ///
    /// `forceCustomerCreation` and the customer number are what a paypoint's
    /// identifier list is satisfied by, and they belong to the app's configuration
    /// rather than to this file.
    private func request(with card: PayabliPayInCardData) -> PayabliPayInRequest {
        request(paying: .card(PayabliPayInPaymentMethod.Card(data: card)))
    }

    private func request(paying method: PayabliPayInPaymentMethod) -> PayabliPayInRequest {
        PayabliPayInRequest(
            paymentMethod: method,
            options: PayInRequests.freshCapture(suppliesCustomer: true)
        )
    }

    /// A card is stored and comes back with a token to charge later.
    func testAStoringACardReturnsAToken() async throws {
        let stored = try await makeFlow().storeMethod(PayabliPayInStoreRequest(
            instrument: .card(try card()),
            options: PayabliPayInStoreOptions(
                forceCustomerCreation: true,
                customerData: PayInDemoCustomer.customerData
            )
        ))

        // The token itself is never printed. `PayabliLogger`'s rules put tokens
        // outside every privacy level, and a stored method is reusable, so a run's
        // output would carry a way to charge the card again.
        let token = try XCTUnwrap(stored.storedMethodId ?? stored.methodReferenceId, "no stored token came back")
        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(stored.method, .card)
        LiveEnvironment.report("PAYABLI_STORED_METHOD env=\(named.name) returned=yes")
    }

    /// An authorization is taken and then voided, so nothing settles.
    func testBAuthorizeThenVoid() async throws {
        let flow = try makeFlow()
        let authorized = try await flow.authorize(request(with: try card()))
        let transId = try XCTUnwrap(
            authorized.transaction?.paymentTransId,
            "authorize returned no paymentTransId: code=\(authorized.code) reason=\(authorized.reason ?? "<nil>")"
        )
        LiveEnvironment.report("PAYABLI_AUTHORIZED env=\(named.name) transId=\(transId) code=\(authorized.code)")

        await reverse(transId, on: flow, whenLeftStanding: "the authorization was left open")
    }

    /// Authorize and capture in one call, so the combined endpoint is exercised as
    /// well as the split one. Voided the same way.
    func testCCaptureThenVoid() async throws {
        let flow = try makeFlow()
        let captured = try await flow.capture(request(with: try card()))
        let transId = try XCTUnwrap(
            captured.transaction?.paymentTransId,
            "capture returned no paymentTransId: code=\(captured.code) reason=\(captured.reason ?? "<nil>")"
        )
        LiveEnvironment.report("PAYABLI_CAPTURED env=\(named.name) transId=\(transId) code=\(captured.code)")

        await reverse(transId, on: flow, whenLeftStanding: "the transaction was left standing")
    }

    /// The shape the capture screen sends with "Send a customer number" off: no
    /// customer number, and the payer named by the form's own fields.
    ///
    /// Which of the two is refused decides where a customer-data failure comes
    /// from. A paypoint matching on a number refuses this outright; a paypoint
    /// matching on email takes it, and an empty form is then what fails.
    func testDTheToggleOffShapeNamesAPayerWithoutANumber() async throws {
        let identity = QAIdentity.current
        let configured = PayInRequests.freshCapture(suppliesCustomer: false)
        let payer = PayabliPayInCustomerData(
            billingEmail: identity.billingEmail,
            firstName: identity.firstName,
            lastName: identity.lastName
        )
        let request = PayabliPayInRequest(
            paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: try card())),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: configured.paymentDetails,
                customerData: payer,
                orderDescription: configured.orderDescription,
                orderId: configured.orderId,
                source: configured.source,
                paymentReference: configured.paymentReference,
                forceCustomerCreation: configured.forceCustomerCreation,
                validation: configured.validation
            )
        )

        let flow = try makeFlow()
        let authorized = try await flow.authorize(request)
        let transId = try XCTUnwrap(
            authorized.transaction?.paymentTransId,
            "the toggle-off shape was refused: code=\(authorized.code) reason=\(authorized.reason ?? "<nil>")"
        )
        LiveEnvironment.report("PAYABLI_TOGGLE_OFF env=\(named.name) transId=\(transId) code=\(authorized.code)")

        await reverse(transId, on: flow, whenLeftStanding: "the toggle-off shape was left open")
    }

    /// The seam the capture screen's reversal button calls, in the app's own process.
    ///
    /// The button records which payment to reverse and the screen drives the call; this
    /// covers the half that reaches the service, so a screen that stops calling it is the
    /// only way the button can break without this failing.
    @MainActor
    func testEReversingThroughTheScreensOwnSeam() async throws {
        let flow = try makeFlow()
        let captured = try await flow.capture(request(with: try card()))
        let transId = try XCTUnwrap(
            captured.transaction?.paymentTransId,
            "capture returned no paymentTransId: code=\(captured.code)"
        )

        // The reversal button is disabled while a submission is in flight, so a flow that
        // never reports the capture finished would leave it permanently untappable.
        XCTAssertFalse(flow.isSubmitting, "the capture never reported itself finished")
        await waitUntilSaved(transId, on: flow)

        // Reported either way. Letting this throw would end the test on a captured payment whose
        // identifier never reached the output, leaving nothing to reconcile it by.
        do {
            let outcome = try await PayInFlowHandle(flow).voidTransaction(transId)
            LiveEnvironment.report(
                "PAYABLI_VOID_SEAM env=\(named.name) transId=\(transId) code=\(outcome.code)"
            )
            // The reversal's own code, not the approval family: a capture's `A0000` would pass
            // that, and reaching the wrong route is what it would mean.
            XCTAssertEqual(
                outcome.code,
                "A0003",
                "the screen's seam did not reverse it, and it needs voiding by hand: \(transId)"
            )
        } catch {
            LiveEnvironment.report(
                "PAYABLI_VOID_SEAM env=\(named.name) transId=\(transId) "
                    + "failed=\(LoggableError.label(for: error))"
            )
            if PayInFailure(error, operation: .void).outcomeIsUnresolved {
                XCTFail(
                    "the screen's seam left the outcome open: read \(transId) back before "
                        + "reversing it again"
                )
            } else {
                XCTFail("the screen's seam threw, and it needs voiding by hand: \(transId)")
            }
        }
    }

    // MARK: - Stored card

    /// A card stored in this run, charged as the method and identifier the store returned.
    private func storedCard(on flow: PayabliPayIn) async throws -> PayabliPayInPaymentMethod {
        let stored = try await flow.storeMethod(PayabliPayInStoreRequest(
            instrument: .card(try card()),
            options: PayabliPayInStoreOptions(
                forceCustomerCreation: true,
                customerData: PayInDemoCustomer.customerData
            )
        ))
        let storedMethodId = try XCTUnwrap(stored.storedMethodId, "no stored method came back")
        return .stored(PayabliPayInPaymentMethod.Stored(method: stored.method, storedMethodId: storedMethodId))
    }

    /// A stored card is authorized by its identifier, then voided.
    func testFAuthorizeAStoredCardThenVoid() async throws {
        let flow = try makeFlow()
        let authorized = try await flow.authorize(request(paying: try await storedCard(on: flow)))
        let transId = try XCTUnwrap(
            authorized.transaction?.paymentTransId,
            "authorize returned no paymentTransId: code=\(authorized.code) reason=\(authorized.reason ?? "<nil>")"
        )
        LiveEnvironment.report("PAYABLI_STORED_AUTHORIZED env=\(named.name) transId=\(transId) code=\(authorized.code)")

        await reverse(transId, on: flow, whenLeftStanding: "the authorization was left open")
    }

    /// A stored card is captured by its identifier, then voided.
    func testGCaptureAStoredCardThenVoid() async throws {
        let flow = try makeFlow()
        let captured = try await flow.capture(request(paying: try await storedCard(on: flow)))
        let transId = try XCTUnwrap(
            captured.transaction?.paymentTransId,
            "capture returned no paymentTransId: code=\(captured.code) reason=\(captured.reason ?? "<nil>")"
        )
        LiveEnvironment.report("PAYABLI_STORED_CAPTURED env=\(named.name) transId=\(transId) code=\(captured.code)")

        await reverse(transId, on: flow, whenLeftStanding: "the transaction was left standing")
    }

    // MARK: - Read back

    func testHACaptureReadsBackCapturedThenVoided() async throws {
        let flow = try makeFlow()
        let captured = try await flow.capture(request(with: try card()))
        let transId = try XCTUnwrap(captured.transaction?.paymentTransId)

        // A read that fails still reverses the capture, so a failed run leaves nothing standing.
        await waitUntilSaved(transId, on: flow)
        let before: PayabliPayInTransaction
        do {
            before = try await flow.readTransaction(transId)
        } catch {
            await reverse(transId, on: flow, whenLeftStanding: "the read-back capture was left standing")
            throw error
        }
        LiveEnvironment.report("PAYABLI_READ env=\(named.name) transId=\(transId) status=\(before.transStatus ?? -99)")
        XCTAssertEqual(before.paymentTransId, transId)
        XCTAssertEqual(before.status, .captured)

        await reverse(transId, on: flow, whenLeftStanding: "the read-back capture was left standing")
        let after = try await flow.readTransaction(transId)
        LiveEnvironment.report("PAYABLI_READ env=\(named.name) transId=\(transId) status=\(after.transStatus ?? -99)")
        XCTAssertEqual(after.status, .voided)
    }

    func testIAnUnknownTransactionIsNotFound() async throws {
        let flow = try makeFlow()

        do {
            _ = try await flow.readTransaction("0-no-such-transaction")
            XCTFail("expected TRANSACTION_NOT_FOUND")
        } catch {
            XCTAssertEqual((error as? any PayabliError)?.type, .transactionNotFound)
        }
    }

    /// A retry that names no payment is refused before anything is sent, so it cannot go out as a new payment.
    func testJARetryNamingNoReferenceIsRefusedUnsent() async throws {
        let recorder = RecordingTransport(sendingThrough: try makeSession().transport)
        let flow = PayabliPayIn(entryPoint: named.entry, environment: named.environment, transport: recorder)
        let fresh = PayInRequests.freshCapture(suppliesCustomer: true)
        let unnamedRetry = PayabliPayInRequest(
            paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: try card())),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: fresh.paymentDetails,
                customerData: fresh.customerData,
                orderDescription: fresh.orderDescription,
                orderId: fresh.orderId,
                source: fresh.source,
                attempt: .retry,
                forceCustomerCreation: fresh.forceCustomerCreation
            )
        )

        do {
            let charged = try await flow.capture(unnamedRetry)
            if let transId = charged.transaction?.paymentTransId {
                await reverse(transId, on: flow, whenLeftStanding: "a retry naming no payment was charged")
            }
            XCTFail("a retry naming no payment was not refused: code=\(charged.code)")
        } catch {
            let refusal = error as? PayabliPayInError.InvalidInput
            XCTAssertEqual(refusal?.reason, "A retry must name the paymentReference of the payment it repeats.")
            XCTAssertEqual(refusal?.field, "paymentReference")
        }
        let sent = await recorder.sent
        XCTAssertEqual(sent, 0, "a request was sent")
    }

    /// A live capture's event carries its attempt and correlator, and the route accepts the batch that holds it. The
    /// correlator, a digest of the key and never the key, is printed when a run asks for identifiers, so the event
    /// can be found.
    func testKACaptureReportsItsAttemptAndCorrelatorAndTheRouteTakesThem() async throws {
        let delivered = DeliveredTelemetry()
        let session = PayabliSession(config: try PayabliConfig(
            entryPoint: named.entry,
            environment: named.environment,
            tokenProvider: { try await Secrets.fetchPaymentMethodAccessToken() }
        ), wiring: SessionWiring(telemetryTransport: delivered), sink: SdkStateSink(), predecessor: nil)
        // The session's own transport, as a production session's telemetry uses: a batch goes out only on a held
        // credential, and only the session that captures holds one.
        let wire = RecordingTransport(sendingThrough: session.transport)
        await delivered.route(through: TelemetryEndpointTransport(transport: wire))
        TelemetryRecorders.install(session.telemetry)
        // The host app's session reports through the process's one channel, so it gets that channel back.
        defer {
            if let host = PayabliSession.current {
                TelemetryRecorders.install(host.telemetry)
            } else {
                TelemetryRecorders.clear()
            }
        }
        let flow = PayabliPayIn(session: session)

        let captured: PayabliPayInResult
        do {
            captured = try await flow.capture(request(with: try card()))
        } catch let unsettled as PayabliPayInError.Unsettled {
            // The service may hold the capture, so it is reversed when the error names its transaction. When it
            // names none, the payment's reference is what reads it back.
            if let transId = unsettled.paymentTransId {
                await reverse(transId, on: flow, whenLeftStanding: "the unsettled capture was left standing")
            } else {
                LiveEnvironment.reportIdentifier(
                    "UNSETTLED_REFERENCE",
                    unsettled.paymentReference ?? "<none>",
                    env: named.name
                )
                XCTFail(
                    "the capture's outcome is unknown and it may be standing: read it back by the reference "
                        + "reported as PAYABLI_UNSETTLED_REFERENCE"
                )
            }
            throw unsettled
        }
        // The code and none of the reason, which is the service's own text.
        let transId = try XCTUnwrap(
            captured.transaction?.paymentTransId,
            "capture returned no paymentTransId: code=\(captured.code)"
        )
        // Reversed before any assertion on the telemetry.
        await reverse(transId, on: flow, whenLeftStanding: "the transaction was left standing")
        await TelemetryRecorders.settled()
        await session.telemetry.flush()

        let accepted = await delivered.accepted.filter { $0.event == TelemetryEventName.payinCaptureCompleted }
        XCTAssertEqual(accepted.count, 1, "the capture's event was not delivered")
        let event = try XCTUnwrap(accepted.first)
        XCTAssertEqual(event.properties["attempt"], "1")
        let correlator = try XCTUnwrap(event.idempotencyKeyHash, "the capture's event carried no correlator")
        let sentCorrelators = await wire.bodies.flatMap(Self.idempotencyKeyHashes(ofCaptureEventsIn:))
        // A batch the route refused is sent again, so a correlator may appear more than once. A failure names no
        // correlator, which is printed only when a run asks for identifiers.
        XCTAssertTrue(
            Set(sentCorrelators) == [correlator],
            "a batch sent did not carry the capture's correlator (\(Set(sentCorrelators).count) distinct sent)"
        )
        LiveEnvironment.reportIdentifier("CORRELATOR", correlator, env: named.name)
    }

    /// The correlator of each capture event in a telemetry batch as it was sent.
    ///
    /// - Parameter body: a request body the telemetry route was sent.
    /// - Returns: each capture event's `idempotencyKeyHash`, in order; empty for a body that is not a batch.
    private static func idempotencyKeyHashes(ofCaptureEventsIn body: Data) -> [String] {
        guard let batch = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let events = batch["events"] as? [[String: Any]]
        else { return [] }
        return events
            .filter { $0["event"] as? String == TelemetryEventName.payinCaptureCompleted }
            .compactMap { $0["idempotencyKeyHash"] as? String }
    }

    // MARK: - Void

    /// Reads `transId` until the service finds it, every 10 seconds for at most 5 minutes.
    ///
    /// A paypoint can save a payment after answering it; until then a void is refused and a read is
    /// not found. Reading is safe to repeat, voiding is not. Past the ceiling the caller goes on.
    ///
    /// - Parameters:
    ///   - transId: The payment's identifier, as the charge returned it.
    ///   - flow: The flow that took the payment.
    private func waitUntilSaved(_ transId: String, on flow: PayabliPayIn) async {
        let deadline = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < deadline {
            do {
                _ = try await flow.readTransaction(transId)
                return
            } catch {
                guard (error as? any PayabliError)?.type == .transactionNotFound else { return }
                LiveEnvironment.report("PAYABLI_NOT_SAVED_YET env=\(named.name) transId=\(transId)")
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Reverses a transaction through the SDK's own member, which is what gives this
    /// path product coverage rather than coverage of a request the test wrote itself.
    ///
    /// The transaction id is reported either way, so one left standing can be found, and what to
    /// do about it is decided here rather than at each call site. A reversal that never answered
    /// is not one that did not happen: sending another would be a second reversal, because the
    /// SDK mints a key per call and the service has nothing to recognise the repeat by.
    private func reverse(
        _ transId: String,
        on flow: PayabliPayIn,
        whenLeftStanding standing: String
    ) async {
        await waitUntilSaved(transId, on: flow)
        do {
            let reversed = try await flow.voidTransaction(transId)
            LiveEnvironment.report(
                "PAYABLI_VOID env=\(named.name) transId=\(transId) code=\(reversed.code)"
            )
            // The reversal's own code rather than the approval family, which a capture's `A0000`
            // also satisfies. The reason is the service's text and is not reported.
            if reversed.code != "A0003" {
                XCTFail("\(standing), and it needs voiding by hand: \(transId)")
            }
        } catch {
            // The classification and none of its message: that message carries the service's
            // own wording, which can quote what was submitted.
            LiveEnvironment.report(
                "PAYABLI_VOID env=\(named.name) transId=\(transId) failed=\(LoggableError.label(for: error))"
            )
            if PayInFailure(error, operation: .void).outcomeIsUnresolved {
                XCTFail(
                    "\(standing), and the reversal may already have applied: read \(transId) "
                        + "back before reversing it again"
                )
            } else {
                XCTFail("\(standing), and it needs voiding by hand: \(transId)")
            }
        }
    }
}

/// Sends every request through the session's own transport and counts them and keeps their bodies, so a test can say
/// none went out or read what did.
private actor RecordingTransport: PayabliTransport {
    private let base: any PayabliTransport
    private(set) var sent = 0
    private(set) var bodies: [Data] = []

    init(sendingThrough base: any PayabliTransport) {
        self.base = base
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        sent += 1
        bodies += request.body.map { [$0] } ?? []
        return try await base.perform(request)
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        sent += 1
        bodies += request.body.map { [$0] } ?? []
        return try await base.performV2(request, decoding: decoding)
    }
}

/// Sends each batch through the route's own transport and keeps the events of every batch it accepted. A batch sent
/// before the route is set is kept for a later flush.
private actor DeliveredTelemetry: TelemetryTransport {
    private var route: TelemetryEndpointTransport?
    private(set) var accepted: [TelemetryEvent] = []

    /// Sets the route every later batch is sent through.
    ///
    /// - Parameter route: the telemetry route's transport.
    func route(through route: TelemetryEndpointTransport) {
        self.route = route
    }

    func send(_ batch: [TelemetryEvent]) async -> TelemetrySendOutcome {
        guard let route else { return .kept }
        let outcome = await route.send(batch)
        if outcome == .delivered {
            accepted += batch
        }
        return outcome
    }
}

/// Counts provider calls across the actor boundary, so a test can say the stale
/// rejection did not reach the host's endpoint again.
private actor ProviderCalls {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

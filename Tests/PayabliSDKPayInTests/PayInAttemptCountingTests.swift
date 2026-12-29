@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import PayabliSDKTestUtils
import XCTest

/// Which events carry an attempt and a correlator, and the number they carry, when an attempt is refused, never
/// leaves the device, runs beside another operation, or runs on a flow built from a session.
///
/// The attempt is the n-th time the payment's key was taken, not the n-th request that reached the network.
@MainActor
final class PayInAttemptCountingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let recorder = InMemoryTelemetryTransport()
    private var telemetry: TelemetryClient?
    private let transport = ScriptedTransport()
    private let minted = MintedKeys()

    // MARK: - Refusals

    func testAFirstSendRefusedOnTheDeviceAfterTakingItsKeyReportsAttemptOneAndThatKeysCorrelator() async throws {
        let refusal = PayabliPayInError.InvalidInput(field: "paymentMethod.cvv", reason: "Security code is invalid.")
        transport.script = [.refusedBeforeHandOff(refusal), .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = try await flow.capture(Self.request(.newPayment))

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["outcome"] }, ["refused_locally", "approved"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "1"], "a refused key is forgotten")
        XCTAssertEqual(events.map(\.idempotencyKeyHash), transport.sentKeys.map(correlator(of:)))
        XCTAssertNotEqual(transport.sentKeys.first, transport.sentKeys.last)
    }

    func testAVoidTheClientRefusesAfterTakingItsKeyReportsAttemptOneAndThatKeysCorrelator() async {
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.voidTransaction(".") }

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["outcome"] }, ["refused_locally"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1"])
        XCTAssertEqual(minted.keys.count, 1)
        XCTAssertEqual(events.map(\.idempotencyKeyHash), minted.keys.map(correlator(of:)))
        XCTAssertTrue(transport.sentKeys.isEmpty, "\(transport.sentKeys)")
    }

    func testARetryDescribingAnotherPaymentCarriesNeitherAnAttemptNorACorrelator() async {
        transport.script = [.lost]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        let refused = await PayInFixture.failure { _ = try await flow.capture(Self.request(.retry, total: 99)) }

        XCTAssertEqual((refused as? any PayabliError)?.type, .retryNotSamePayment)
        let last = await payInEvents().last
        XCTAssertEqual(last?.properties["outcome"], "refused_locally")
        XCTAssertNil(last?.properties["attempt"])
        XCTAssertNil(last?.idempotencyKeyHash)
    }

    func testANewPaymentOnAReferenceWhoseKeyIsHeldCarriesNeitherAnAttemptNorACorrelator() async {
        transport.script = [.lost]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        let refused = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }

        XCTAssertEqual((refused as? any PayabliError)?.type, .paymentReferenceOpen)
        let last = await payInEvents().last
        XCTAssertEqual(last?.properties["outcome"], "refused_locally")
        XCTAssertNil(last?.properties["attempt"])
        XCTAssertNil(last?.idempotencyKeyHash)
    }

    // MARK: - Sends that never left

    func testARetryThatNeverLeftStillCountsAndTheNextSendCountsOn() async throws {
        transport.script = [.lost, .lostBeforeHandOff, .tokenFetchFailed, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.retry)) }
        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.retry)) }
        _ = try await flow.capture(Self.request(.retry))

        let events = await payInEvents()
        XCTAssertEqual(Set(transport.sentKeys).count, 1, "\(transport.sentKeys)")
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2", "3", "4"])
        XCTAssertEqual(Set(events.map(\.idempotencyKeyHash)), [correlator(of: transport.sentKeys.first)])
    }

    // MARK: - Each route's retry

    func testAnAuthorizationRetryIsTheSecondAttempt() async throws {
        transport.script = [.lost, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.authorize(Self.request(.newPayment)) }
        _ = try await flow.authorize(Self.request(.retry))

        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), ["payin.authorize.completed", "payin.authorize.completed"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(Set(events.map(\.idempotencyKeyHash)), [correlator(of: transport.sentKeys.first)])
    }

    func testARepeatCaptureOfAnAuthorizationIsTheSecondAttempt() async throws {
        transport.script = [.lost, .approved]
        let flow = makeFlow()
        let authorized = PayabliPayInAuthorizedRequest(
            transId: "trans-1", paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1)
        )

        _ = await PayInFixture.failure { _ = try await flow.captureAuthorizedTransaction(authorized) }
        _ = try await flow.captureAuthorizedTransaction(authorized)

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(Set(events.map(\.idempotencyKeyHash)), [correlator(of: transport.sentKeys.first)])
    }

    func testACaptureTheFormSubmitsReportsItsAttemptAndItsKeysCorrelator() async throws {
        transport.script = [.approved]
        let flow = makeFlow()
        let request = PayInFixture.request(cardOnly: true)

        _ = try await flow.submitConfigured(request, for: .capture(request.options), origin: .form)

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["origin"] }, ["form"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1"])
        XCTAssertEqual(events.map(\.idempotencyKeyHash), transport.sentKeys.map(correlator(of:)))
    }

    // MARK: - Two operations at once

    /// Each operation reports its own attempt: one still sending does not lend its attempt or correlator to another
    /// that ends meanwhile, on the same flow or on another.
    func testOperationsThatEndWhileACaptureIsSendingReportOnlyTheirOwnAttempt() async throws {
        let hanging = HangingFirstSend(then: transport)
        transport.script = [.approved]
        let flow = makeFlow(over: hanging)
        let other = ScriptedTransport()
        other.script = [.approved]
        let otherFlow = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: other)
        otherFlow.newIdempotencyKey = { "7c1e0d2b-other" }

        let sending = Task { try await flow.capture(Self.request(.newPayment)) }
        await hanging.firstArrival()
        _ = try? await flow.readTransaction("trans-1")
        let secondCapture = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment, reference: "p2")) }
        let void = await PayInFixture.failure { _ = try await flow.voidTransaction("trans-2") }
        _ = try await otherFlow.voidTransaction("trans-3")
        sending.cancel()
        _ = try? await sending.value

        XCTAssertTrue(secondCapture is PayabliPayInError.AlreadySubmitting, "\(type(of: secondCapture))")
        XCTAssertTrue(void is PayabliPayInError.AlreadySubmitting, "\(type(of: void))")
        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), [
            "payin.read.completed", "payin.capture.completed", "payin.void.completed", "payin.void.completed",
            "payin.capture.completed"
        ])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, [nil, nil, nil, "1", "1"])
        XCTAssertEqual(events.map(\.idempotencyKeyHash), [
            nil, nil, nil, correlator(of: other.sentKeys.first), correlator(of: hanging.firstKey)
        ])
        XCTAssertEqual(events.last?.properties["outcome"], "interrupted")
    }

    // MARK: - A flow built from a session

    func testAFlowBuiltFromASessionReportsEachAttemptAndOneCorrelator() async throws {
        let wire = SessionWire()
        StubURLProtocol.handler = { request in try wire.answer(request) }
        defer { StubURLProtocol.handler = nil }
        let session = PayabliSession(
            config: try PayabliConfig(entryPoint: "entry", environment: .sandbox, tokenProvider: { "token" }),
            wiring: SessionWiring(urlSession: StubURLProtocol.makeSession(), telemetryTransport: recorder),
            sink: SdkStateSink(),
            predecessor: nil
        )
        TelemetryRecorders.install(session.telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        let flow = PayabliPayIn(session: session)
        flow.newIdempotencyKey = { "5b9d3e7a-session-key" }

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = try await flow.capture(Self.request(.retry))

        await TelemetryRecorders.settled()
        await session.telemetry.flush()
        let events = await recorder.batches.joined().filter { $0.event == TelemetryEventName.payinCaptureCompleted }
        XCTAssertEqual(wire.keys, ["5b9d3e7a-session-key", "5b9d3e7a-session-key"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(events.map(\.idempotencyKeyHash), wire.keys.map(correlator(of:)))
    }

    // MARK: - Helpers

    private func makeFlow(over base: (any PayabliTransport)? = nil) -> PayabliPayIn {
        let telemetry = TelemetryClient(
            configuration: .init(entry: "entry", environment: "sandbox"),
            transport: recorder,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            lifecycle: ManualAppLifecycle(),
            deviceId: { nil },
            queued: []
        )
        self.telemetry = telemetry
        TelemetryRecorders.install(telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        let flow = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: base ?? transport)
        let minted = minted
        flow.newIdempotencyKey = { minted.next() }
        return flow
    }

    /// The card-not-present flow's own events, in the order they were recorded.
    private func payInEvents() async -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await telemetry?.flush()
        return await recorder.batches.joined().filter { $0.event.hasPrefix("payin.") }
    }

    private func correlator(of key: String?) -> String? {
        key.map { TelemetryPaymentCorrelator(idempotencyKey: $0).value }
    }

    /// A stored-card capture under `reference`, so a lost first attempt holds a key a retry takes.
    private static func request(
        _ attempt: PayabliAttempt,
        reference: String = "p1",
        total: Double = 12.34
    ) -> PayabliPayInRequest {
        PayabliPayInRequest(
            paymentMethod: .stored(PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: "stored-1")),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: total),
                paymentReference: reference,
                attempt: attempt
            )
        )
    }
}

/// Makes each key a flow asks for and keeps them, so a key that never reached a transport can still be named.
private final class MintedKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []

    var keys: [String] {
        lock.withLock { made }
    }

    func next() -> String {
        lock.withLock {
            let key = "3f2a1c4e-0b6d-4e8f-9a1b-\(made.count + 1)"
            made.append(key)
            return key
        }
    }
}

/// Answers a session's requests: the first is lost after it left, every later one is approved. Keeps the key each sent.
private final class SessionWire: @unchecked Sendable {
    private static let approved = Data("""
    {"code":"A0000","reason":"Approved","responseData":{"authCode":"1","referenceId":"trans-1"}}
    """.utf8)

    private let lock = NSLock()
    private var sent: [String] = []

    var keys: [String] {
        lock.withLock { sent }
    }

    func answer(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let isFirst = lock.withLock {
            sent.append(request.value(forHTTPHeaderField: "idempotencyKey") ?? "")
            return sent.count == 1
        }
        if isFirst {
            throw URLError(.networkConnectionLost)
        }
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
        return (response ?? HTTPURLResponse(), Self.approved)
    }
}

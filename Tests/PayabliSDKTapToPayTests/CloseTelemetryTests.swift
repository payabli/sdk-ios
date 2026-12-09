@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

/// Every close reports `ttp.close.started`, then `ttp.close.succeeded` or `ttp.close.failed`, as a charge's own close
/// (`origin` `charge`) or through `closeCapturedCharge` (`origin` `retry`). A failure says what the host was told.
@available(iOS 16.7, *)
@MainActor
final class CloseTelemetryTests: XCTestCase {
    private static let wire = CloseWire()
    private static let opened = "TXN-OPENED"
    private static let sale = PayabliTTPPaymentDetails(amount: 1, currency: .usd)
    private static let failedKeys: Set<String> = [
        "outcome", "code", "duration_ms", "error_number", "failure_type", "origin", "capture", "http_status", "reason"
    ]
    private let keys = ChargeKeyStore()
    private let held = HeldPayments()
    private let live = Liveness()

    override func setUp() {
        super.setUp()
        Self.wire.reset()
        StubURLProtocol.handler = Self.wire.handle
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        Self.wire.reset()
        super.tearDown()
    }

    // MARK: - The charge's own close

    func testAChargeWhoseCloseLandsReportsItsCloseAsTheCharges() async throws {
        let (terminal, transport) = try await makeReadyTerminal()

        _ = try await terminal.charge(paymentDetails: Self.sale)

        let closes = await reported(terminal, transport)
        XCTAssertEqual(closes.map(\.event), ["ttp.close.started", "ttp.close.succeeded"])
        XCTAssertEqual(closes.map { $0.properties["origin"] }, ["charge", "charge"])
        XCTAssertNotNil(Int(closes.last?.properties["duration_ms"] ?? ""), "\(closes)")
    }

    func testAChargeCancelledWhileItsCloseIsInFlightReportsHowTheCloseEnded() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.holdUpdates()

        let charging = Task { try await terminal.charge(paymentDetails: Self.sale) }
        await Self.wire.waitUntilAnUpdateArrives()
        charging.cancel()
        Self.wire.release()
        let result = try await charging.value

        XCTAssertFalse(result.paymentTransId.isEmpty, "the cancelled caller was not handed the payment")
        let closes = await reported(terminal, transport)
        XCTAssertEqual(closes.map(\.event), ["ttp.close.started", "ttp.close.succeeded"], "\(closes.map(\.properties))")
        XCTAssertEqual(closes.map { $0.properties["origin"] }, ["charge", "charge"])
    }

    func testAChargeWhoseCloseFailsReportsWhatTheHostWasTold() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [500])

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.capture, .charged, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["origin"], "charge")
        XCTAssertEqual(failed.properties["capture"], "charged")
        XCTAssertEqual(failed.properties["http_status"], "500")
        XCTAssertEqual(failed.properties["error_number"], String(PayabliErrorType.paymentNotClosed.number))
        XCTAssertEqual(failed.properties["outcome"], "failed")
        XCTAssertEqual(failed.properties["failure_type"], "PayabliPaymentError")
        XCTAssertNil(failed.properties["reason"], "only the no-record refusal carries a reason")
    }

    func testADeclinedCardWhoseCloseFailsReportsItNotCharged() async throws {
        let (terminal, transport) = try await makeReadyTerminal(read: .declined)
        Self.wire.script(updates: [500])

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(failed.properties["capture"], "not_charged")
        XCTAssertEqual(failed.properties["outcome"], "failed", "a close is never a decline")
    }

    func testAFailedReadsCloseTheProcessorHasNoRecordOfReportsTheReasonAndNothingCharged() async throws {
        let (terminal, transport) = try await makeReadyTerminal(readFailure: PayabliTTPError.nfcFailed(reason: "tap failed"))
        Self.wire.script(updates: [400], refusal: "E9070", detail: "Reworded for E9070")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .paymentNotTaken, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["origin"], "charge")
        XCTAssertEqual(failed.properties["reason"], "processor_no_record")
        XCTAssertEqual(failed.properties["capture"], "not_charged")
        XCTAssertEqual(failed.properties["http_status"], "400")
    }

    func testAFailedReadsCloseRefusedForTheMerchantReportsTheSameReasonAndNothingCharged() async throws {
        let (terminal, transport) = try await makeReadyTerminal(readFailure: PayabliTTPError.nfcFailed(reason: "tap failed"))
        Self.wire.script(updates: [400], refusal: "E9071", detail: "Reworded for E9071")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .merchantCredentialsRefused, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["origin"], "charge")
        XCTAssertEqual(failed.properties["http_status"], "400")
        XCTAssertEqual(failed.properties["reason"], "processor_no_record")
        XCTAssertEqual(failed.properties["code"], "E9071")
        XCTAssertEqual(failed.properties["capture"], "not_charged")
    }

    func testARetryResendingItsKeyWhoseCloseTheProcessorHasNoRecordOfReportsItUnknown() async throws {
        let (terminal, transport) = try await makeReadyTerminal(readFailure: PayabliTTPError.nfcFailed(reason: "tap failed"))
        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }
        Self.wire.script(updates: [400], refusal: "E9070", detail: "Reworded for E9070")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale, attempt: .retry) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.capture, .unknown, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["reason"], "processor_no_record")
        XCTAssertEqual(failed.properties["capture"], "unknown")
    }

    func testAFailedReadsCloseNothingAnsweredCarriesNoStatus() async throws {
        let (terminal, transport) = try await makeReadyTerminal(readFailure: PayabliTTPError.nfcFailed(reason: "tap failed"))
        StubURLProtocol.handler = { request in
            if request.url?.path.contains("/MoneyIn/update/") == true {
                throw URLError(.notConnectedToInternet)
            }
            return try Self.wire.handle(request)
        }

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertNil(failed.properties["http_status"], "\(failed.properties)")
        XCTAssertNil(failed.properties["reason"])
        XCTAssertEqual(failed.properties["capture"], told.map { Self.spelled($0.capture) })
        XCTAssertNotNil(failed.properties["failure_type"])
    }

    func testAChargeRefusedAsRetiredReportsItsCloseNotCharged() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        StubURLProtocol.handler = { [live] request in
            if request.url?.path.contains("/MoneyIn/initiate") == true {
                live.value = false
            }
            return try Self.wire.handle(request)
        }
        Self.wire.script(updates: [500])

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .sessionNotInitialized, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["origin"], "charge")
        XCTAssertEqual(failed.properties["capture"], "not_charged")
    }

    func testAnApprovedReadsCloseRefusedWithANoRecordCodeReportsTheReasonAndTheCharge() async throws {
        for code in ["E9070", "E9071"] {
            let (terminal, transport) = try await makeReadyTerminal()
            Self.wire.script(updates: [400], refusal: code, detail: "Reworded for \(code)")

            let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

            let failed = try await oneFailure(terminal, transport)
            XCTAssertEqual(told?.capture, .charged, "the fixture itself is broken if this fails")
            XCTAssertEqual(failed.properties["origin"], "charge", code)
            XCTAssertEqual(failed.properties["capture"], "charged", code)
            XCTAssertEqual(failed.properties["reason"], "processor_no_record", code)
            XCTAssertEqual(failed.properties["code"], code)
        }
    }

    func testAChargeRefusedAsRetiredWhoseCloseFindsNoRecordReportsTheReason() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        StubURLProtocol.handler = { [live] request in
            if request.url?.path.contains("/MoneyIn/initiate") == true {
                live.value = false
            }
            return try Self.wire.handle(request)
        }
        Self.wire.script(updates: [400], refusal: "E9071", detail: "Reworded for E9071")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .sessionNotInitialized, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["capture"], "not_charged")
        XCTAssertEqual(failed.properties["reason"], "processor_no_record")
        XCTAssertEqual(failed.properties["code"], "E9071")
    }

    func testARetryResendingItsKeyRefusedAsRetiredReportsItsCloseUnknown() async throws {
        let (terminal, transport) = try await makeReadyTerminal(readFailure: PayabliTTPError.nfcFailed(reason: "tap failed"))
        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }
        StubURLProtocol.handler = { [live] request in
            if request.url?.path.contains("/MoneyIn/initiate") == true {
                live.value = false
            }
            return try Self.wire.handle(request)
        }
        Self.wire.script(updates: [500])

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale, attempt: .retry) }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .sessionNotInitialized, "the fixture itself is broken if this fails")
        XCTAssertEqual(told?.capture, .unknown, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["capture"], "unknown")
    }

    // MARK: - closeCapturedCharge

    func testACloseThatLandsReportsItsCloseAsARetry() async throws {
        let (terminal, transport) = try await makeReadyTerminal()

        try await terminal.closeCapturedCharge(paymentTransId: "TXN-EARLIER")

        let closes = await reported(terminal, transport)
        XCTAssertEqual(closes.map(\.event), ["ttp.close.started", "ttp.close.succeeded"])
        XCTAssertEqual(closes.map { $0.properties["origin"] }, ["retry", "retry"])
        XCTAssertNotNil(Int(closes.last?.properties["duration_ms"] ?? ""), "\(closes)")
    }

    func testAFailedCloseOfAPaymentNotHeldReportsItUnknown() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [500])

        _ = await Self.failure { try await terminal.closeCapturedCharge(paymentTransId: "TXN-EARLIER") }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(failed.properties["origin"], "retry")
        XCTAssertEqual(failed.properties["capture"], "unknown")
        XCTAssertEqual(failed.properties["http_status"], "500")
        XCTAssertEqual(failed.properties["error_number"], String(PayabliErrorType.paymentNotClosed.number))
        XCTAssertEqual(failed.properties["failure_type"], "PayabliPaymentError")
    }

    func testAFailedCloseOfAHeldPaymentReportsTheReadersCapture() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [500])
        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let told = await Self.failure { try await terminal.closeCapturedCharge(paymentTransId: Self.opened) }

        let retries = try await failures(terminal, transport).filter { $0.properties["origin"] == "retry" }
        XCTAssertEqual(told?.capture, .charged, "the fixture itself is broken if this fails")
        XCTAssertEqual(retries.count, 1, "\(retries)")
        XCTAssertEqual(retries.first?.properties["capture"], "charged")
    }

    func testACloseTheCallerMayNotMakeReportsTheNumberItWasTold() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [400], refusal: "E9001")

        let told = await Self.failure { try await terminal.closeCapturedCharge(paymentTransId: "TXN-EARLIER") }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertEqual(told?.type, .permissionDenied, "the fixture itself is broken if this fails")
        XCTAssertEqual(failed.properties["error_number"], String(PayabliErrorType.permissionDenied.number))
        XCTAssertEqual(failed.properties["http_status"], "400")
        XCTAssertEqual(failed.properties["code"], "E9001")
    }

    func testARetrysCloseRefusedWithANoRecordCodeReportsTheReasonAndTheCode() async throws {
        let cases: [(refusal: String?, detail: String, reason: String?)] = [
            ("E9070", "Reworded for E9070", "processor_no_record"),
            ("E9071", "Reworded for E9071", "processor_no_record"),
            (nil, "Unable to locate the transaction with the payment processor", nil)
        ]
        for scripted in cases {
            let (terminal, transport) = try await makeReadyTerminal()
            Self.wire.script(updates: [400], refusal: scripted.refusal, detail: scripted.detail)

            _ = await Self.failure { try await terminal.closeCapturedCharge(paymentTransId: "TXN-EARLIER") }

            let failed = try await oneFailure(terminal, transport)
            let label = scripted.refusal ?? "no code"
            XCTAssertEqual(failed.properties["origin"], "retry", label)
            XCTAssertEqual(failed.properties["http_status"], "400", label)
            XCTAssertEqual(failed.properties["reason"], scripted.reason, label)
            if let code = scripted.refusal {
                XCTAssertEqual(failed.properties["code"], code)
            }
        }
    }

    func testAFailedCloseCarriesOnlyItsDeclaredKeysAndNoText() async throws {
        let (terminal, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [500], refusal: "SENTINEL")

        _ = await Self.failure { try await terminal.closeCapturedCharge(paymentTransId: "TXN-EARLIER") }

        let failed = try await oneFailure(terminal, transport)
        XCTAssertTrue(Set(failed.properties.keys).isSubset(of: Self.failedKeys), "\(failed.properties.keys.sorted())")
        XCTAssertFalse(failed.properties.values.contains { $0.contains("refused") }, "\(failed.properties)")
        XCTAssertFalse(failed.properties.values.contains { $0.contains("TXN-") }, "\(failed.properties)")
    }

    func testACloseEndingAfterItsSessionIsReplacedReportsOnTheNewChannelUnderItsOwnSession() async {
        let (first, _) = Self.client()
        let (second, secondTransport) = Self.client()
        TelemetryRecorders.install(first)
        addTeardownBlock { TelemetryRecorders.clear() }
        let reports = TapToPayReports(session: first.context)

        reports.closeStarted(.charge)
        TelemetryRecorders.install(second)
        reports.closeSucceeded(.charge, after: .milliseconds(5))
        reports.closeFailed(
            PayabliTTPError.readerCredentialsUnusable,
            origin: .retry,
            capture: .unknown,
            processorHasNoRecord: false,
            type: .paymentNotClosed,
            after: .milliseconds(5)
        )
        await TelemetryRecorders.settled()
        await second.flush()

        let ends = await secondTransport.batches.flatMap { $0 }.filter { $0.event.hasPrefix("ttp.close.") }
        XCTAssertEqual(ends.map(\.event), ["ttp.close.succeeded", "ttp.close.failed"])
        XCTAssertTrue(ends.allSatisfy { $0.sessionId == first.sessionId }, "\(ends.map(\.sessionId))")
    }

    // MARK: - Helpers

    /// - Returns: a client for this suite's entry point and environment, and the transport it sends to.
    private static func client() -> (TelemetryClient, InMemoryTelemetryTransport) {
        let transport = InMemoryTelemetryTransport()
        let client = TelemetryClient(
            configuration: .init(entry: "e", environment: "sandbox"),
            transport: transport,
            sleep: ManualTelemetryClock().sleep,
            lifecycle: ManualAppLifecycle(),
            deviceId: { nil },
            queued: []
        )
        return (client, transport)
    }

    /// The close events the terminal reported, in the order they reached the transport, after every report was sent.
    private func reported(_ terminal: PayabliTTP, _ transport: InMemoryTelemetryTransport) async -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await terminal.session.telemetry.flush()
        return await transport.batches.flatMap { $0 }.filter { $0.event.hasPrefix("ttp.close.") }
    }

    private func failures(
        _ terminal: PayabliTTP,
        _ transport: InMemoryTelemetryTransport
    ) async throws -> [TelemetryEvent] {
        let closes = await reported(terminal, transport)
        XCTAssertEqual(
            closes.filter { $0.event == "ttp.close.started" }.count,
            closes.filter { $0.event != "ttp.close.started" }.count,
            "every close that started ended once: \(closes.map(\.event))"
        )
        return closes.filter { $0.event == "ttp.close.failed" }
    }

    private func oneFailure(
        _ terminal: PayabliTTP,
        _ transport: InMemoryTelemetryTransport,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> TelemetryEvent {
        let failed = try await failures(terminal, transport)
        XCTAssertEqual(failed.count, 1, "\(failed)", file: file, line: line)
        return try XCTUnwrap(failed.first, file: file, line: line)
    }

    private static func spelled(_ capture: PayabliTTPCapture) -> String {
        switch capture {
        case .notCharged: "not_charged"
        case .unknown: "unknown"
        case .charged: "charged"
        }
    }

    private func makeReadyTerminal(
        read outcome: CardReadOutcome = .approved,
        readFailure: Error? = nil
    ) async throws -> (PayabliTTP, InMemoryTelemetryTransport) {
        let provider = MockTapToPayProvider()
        provider.readingResult = readFailure.map { .failure($0) }
            ?? .success(CardReadResult(provider: "mock", encryptedPayload: Data(), outcome: outcome))
        let transport = InMemoryTelemetryTransport()
        let config = try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { "token" })
        let terminal = PayabliTTP(
            config: config,
            provider: provider,
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession(),
            telemetry: transport,
            isLive: { [live] in live.value },
            chargeKeys: keys,
            heldPayments: held
        )
        try await terminal.initialize()
        XCTAssertEqual(terminal.sessionState, .ready, "the fixture itself is broken if this fails")
        return (terminal, transport)
    }

    private static func failure(_ body: @MainActor () async throws -> Void) async -> TapToPayError? {
        do {
            try await body()
            XCTFail("expected a failure")
        } catch let failure as TapToPayError {
            return failure
        } catch {
            XCTFail("expected a TapToPayError, got \(error)")
        }
        return nil
    }
}

/// Whether the terminal's session is still the installed one, as a case sets it.
private final class Liveness: @unchecked Sendable {
    private let lock = NSLock()
    private var live = true

    var value: Bool {
        get { lock.withLock { live } }
        set { lock.withLock { live = newValue } }
    }
}

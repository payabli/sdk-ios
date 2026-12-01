@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

/// A charge reports `ttp.charge.started`, then `ttp.charge.succeeded` or `ttp.charge.failed`; the read inside it
/// reports `ttp.nfc.started`, then `ttp.nfc.succeeded` or `ttp.nfc.failed`. A failure says what the host was told; a
/// caller's withdrawal or a dismissed tap reports no end.
@available(iOS 16.7, *)
@MainActor
final class ChargeTelemetryTests: XCTestCase {
    private static let wire = CloseWire()
    private static let sale = PayabliTTPPaymentDetails(amount: 1, currency: .usd)
    private static let vendorWords = "Charges: the vendor's own words"
    private let keys = ChargeKeyStore()
    private let held = HeldPayments()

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

    // MARK: - A charge that succeeds

    func testAnApprovedChargeReportsTheChargeAroundTheRead() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal()

        _ = try await terminal.charge(paymentDetails: Self.sale)

        let events = await reported(terminal, transport)
        XCTAssertEqual(
            events.map(\.event),
            ["ttp.charge.started", "ttp.nfc.started", "ttp.nfc.succeeded", "ttp.charge.succeeded"]
        )
        guard events.count == 4 else { return }
        XCTAssertNotNil(Int(events[2].properties["duration_ms"] ?? ""), "\(events[2].properties)")
        XCTAssertNotNil(Int(events[3].properties["duration_ms"] ?? ""), "\(events[3].properties)")
    }

    // MARK: - A read the reader refused

    func testAReadTheVendorRefusedReportsItsKindAndCodeThenTheCharge() async throws {
        let refusal = PayabliTTPError.readerDeviceRefused(
            reason: Self.vendorWords,
            refusal: ReaderRefusal(kind: .deviceDenied, code: "677")
        )
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: refusal)

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let events = await reported(terminal, transport)
        XCTAssertEqual(
            events.map(\.event),
            ["ttp.charge.started", "ttp.nfc.started", "ttp.nfc.failed", "ttp.charge.failed"]
        )
        guard events.count == 4 else { return }
        let read = events[2].properties
        XCTAssertEqual(read["outcome"], "failed")
        XCTAssertEqual(read["reason"], "device_denied")
        XCTAssertEqual(read["code"], "677")
        XCTAssertEqual(read["error_number"], told.map { String($0.code) })
        XCTAssertNotNil(Int(read["duration_ms"] ?? ""), "\(read)")
        let charge = events[3].properties
        XCTAssertEqual(charge["outcome"], "failed")
        XCTAssertEqual(charge["code"], "677")
        XCTAssertEqual(charge["error_number"], told.map { String($0.code) })
        XCTAssertEqual(charge["failure_type"], "PayabliTTPError")
        XCTAssertNotNil(Int(charge["duration_ms"] ?? ""), "\(charge)")
    }

    func testARefusalWhoseMeaningTheVendorHasNotStatedIsReportedAsOne() async throws {
        let refusal = PayabliTTPError.readerDeviceRefused(
            reason: Self.vendorWords,
            refusal: ReaderRefusal(kind: .deviceDeniedUnconfirmed, code: "705")
        )
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: refusal)

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let read = try await oneEvent("ttp.nfc.failed", terminal, transport)
        XCTAssertEqual(read.properties["reason"], "device_denied_unconfirmed")
        XCTAssertEqual(read.properties["code"], "705")
    }

    func testAReaderFailureWithNoCodeCarriesNone() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(
            readFailure: PayabliTTPError.nfcFailed(reason: Self.vendorWords)
        )

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let read = try await oneEvent("ttp.nfc.failed", terminal, transport)
        XCTAssertEqual(read.properties["reason"], "unclassified")
        XCTAssertNil(read.properties["code"], "\(read.properties)")
        let charge = try await oneEvent("ttp.charge.failed", terminal, transport)
        XCTAssertNil(charge.properties["code"], "\(charge.properties)")
    }

    func testASessionThatEndedDuringTheReadIsReportedAsUnusable() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(
            readFailure: PayabliTTPError.readerSessionExpired(capture: .unknown)
        )

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let read = try await oneEvent("ttp.nfc.failed", terminal, transport)
        XCTAssertEqual(read.properties["reason"], "session_unusable")
    }

    func testAnErrorTheReaderDidNotClassifyEndsTheChargeAndNotTheRead() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: Unforeseen())

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.nfc.started", "ttp.charge.failed"])
        XCTAssertEqual(events.last?.properties["failure_type"], "Unforeseen")
    }

    // MARK: - What the processor answered

    func testADeclinedCardIsADeclineCarryingTheProcessorsState() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(read: .declined, state: "DECLINED")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .cardDeclined, "the fixture itself is broken if this fails")
        let events = await reported(terminal, transport)
        XCTAssertEqual(
            events.map(\.event),
            ["ttp.charge.started", "ttp.nfc.started", "ttp.nfc.succeeded", "ttp.charge.failed"]
        )
        guard events.count == 4 else { return }
        let charge = events[3].properties
        XCTAssertEqual(charge["outcome"], "declined")
        XCTAssertEqual(charge["code"], "DECLINED")
        XCTAssertEqual(charge["error_number"], told.map { String($0.code) })
    }

    func testAnUnnamedStateIsAFailureCarryingTheProcessorsState() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(read: .indeterminate, state: "WAITING")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let charge = try await oneEvent("ttp.charge.failed", terminal, transport).properties
        XCTAssertEqual(charge["outcome"], "failed")
        XCTAssertEqual(charge["code"], "WAITING")
        XCTAssertEqual(charge["error_number"], told.map { String($0.code) })
    }

    func testAnApprovalWhoseCloseFailsIsAFailureAndNeverADecline() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [400], refusal: "E0402")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .paymentNotClosed, "the fixture itself is broken if this fails")
        let charge = try await oneEvent("ttp.charge.failed", terminal, transport).properties
        XCTAssertEqual(charge["outcome"], "failed")
        XCTAssertEqual(charge["error_number"], told.map { String($0.code) })
        XCTAssertEqual(charge["code"], "E0402")
    }

    func testACloseThatFailsAfterTheCallerWithdrawsIsStillAFailure() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal()
        Self.wire.script(updates: [400], refusal: "E0402")
        Self.wire.holdUpdates()

        let charging = Task { try await terminal.charge(paymentDetails: Self.sale) }
        await Self.wire.waitUntilAnUpdateArrives()
        charging.cancel()
        Self.wire.release()
        let told = await Self.failure { _ = try await charging.value }

        XCTAssertEqual(told?.type, .paymentNotClosed, "the fixture itself is broken if this fails")
        let charge = try await oneEvent("ttp.charge.failed", terminal, transport).properties
        XCTAssertEqual(charge["outcome"], "failed")
        XCTAssertEqual(charge["code"], "E0402")
    }

    func testAnOpeningTheServiceRefusesIsADecline() async throws {
        let (terminal, provider, transport) = try await makeReadyTerminal()
        Self.wire.refuseOpening(code: "D01")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .paymentNotOpened, "the fixture itself is broken if this fails")
        XCTAssertEqual(provider.startReadingCalls, 0)
        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.charge.failed"])
        XCTAssertEqual(events.last?.properties["outcome"], "declined")
        XCTAssertEqual(events.last?.properties["code"], "D01")
        XCTAssertEqual(events.last?.properties["error_number"], told.map { String($0.code) })
    }

    // MARK: - A charge nobody failed

    func testADismissedTapSheetReportsNoFailure() async throws {
        let dismissed = PayabliTTPError.nfcFailed(reason: "\(PayabliTTPError.cancellationReasonPrefix) dismissed")
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: dismissed)

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .userCancelled, "the fixture itself is broken if this fails")
        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.nfc.started"])
    }

    func testADismissedTapWhoseCloseTheProcessorHasNoRecordOfReportsNoFailure() async throws {
        let dismissed = PayabliTTPError.nfcFailed(reason: "\(PayabliTTPError.cancellationReasonPrefix) dismissed")
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: dismissed)
        Self.wire.script(updates: [400], detail: "Unable to locate the transaction with the payment processor")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .paymentNotTaken, "the fixture itself is broken if this fails")
        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.nfc.started"])
    }

    func testACancelledReadWhoseCloseTheProcessorHasNoRecordOfReportsOnlyTheClose() async throws {
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: CancellationError())
        Self.wire.script(updates: [400], detail: "Unable to locate the transaction with the payment processor")

        let told = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        XCTAssertEqual(told?.type, .paymentNotTaken, "the fixture itself is broken if this fails")
        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.nfc.started"])
        let closes = await transport.batches.flatMap { $0 }.filter { $0.event == "ttp.close.failed" }
        XCTAssertEqual(closes.map { $0.properties["reason"] }, ["processor_no_record"])
    }

    func testACallerWhoWithdrawsWhileTheReaderWaitsReportsNoFailure() async throws {
        let (terminal, provider, transport) = try await makeReadyTerminal(readFailure: CancellationError())
        let asked = expectation(description: "the reader is waiting for a card")
        provider.whileReading = {
            asked.fulfill()
            try? await Task.sleep(for: .seconds(5))
        }

        let charging = Task { try await terminal.charge(paymentDetails: Self.sale) }
        await fulfillment(of: [asked], timeout: 5)
        charging.cancel()
        _ = await Self.failure { _ = try await charging.value }

        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started", "ttp.nfc.started"])
    }

    func testACallerWhoWithdrawsBeforeTheReadReportsNoFailure() async throws {
        let (terminal, provider, transport) = try await makeReadyTerminal()

        let charging = Task { try await terminal.charge(paymentDetails: Self.sale) }
        charging.cancel()
        let thrown: Error? = await {
            do {
                _ = try await charging.value
                return nil
            } catch {
                return error
            }
        }()

        XCTAssertTrue(thrown is CancellationError, "the fixture itself is broken if this fails: \(String(describing: thrown))")
        XCTAssertEqual(provider.startReadingCalls, 0)
        let events = await reported(terminal, transport)
        XCTAssertEqual(events.map(\.event), ["ttp.charge.started"])
    }

    // MARK: - What no event carries

    func testNoEventCarriesThePaymentTheVendorsWordsOrAnUndeclaredKey() async throws {
        let refusal = PayabliTTPError.readerUnavailable(
            reason: "\(Self.vendorWords) TXN-OPENED",
            refusal: ReaderRefusal(kind: .unclassified, code: "999")
        )
        let (terminal, _, transport) = try await makeReadyTerminal(readFailure: refusal)

        _ = await Self.failure { _ = try await terminal.charge(paymentDetails: Self.sale) }

        let events = await reported(terminal, transport)
        XCTAssertEqual(events.count, 4, "\(events.map(\.event))")
        for event in events {
            let declared = try XCTUnwrap(TelemetryCatalog.events[event.event]).map(\.rawValue)
            XCTAssertTrue(Set(event.properties.keys).isSubset(of: declared), "\(event.event): \(event.properties)")
            for value in event.properties.values {
                XCTAssertFalse(value.contains("TXN-OPENED"), "\(event.event) carries the payment: \(value)")
                XCTAssertFalse(value.contains("vendor"), "\(event.event) carries the vendor's words: \(value)")
            }
        }
    }

    // MARK: - Helpers

    private struct Unforeseen: Error {}

    /// The charge and read events the terminal reported, in the order they reached the transport.
    private func reported(_ terminal: PayabliTTP, _ transport: InMemoryTelemetryTransport) async -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await terminal.session.telemetry.flush()
        return await transport.batches.flatMap { $0 }.filter {
            $0.event.hasPrefix("ttp.charge.") || $0.event.hasPrefix("ttp.nfc.")
        }
    }

    private func oneEvent(
        _ name: String,
        _ terminal: PayabliTTP,
        _ transport: InMemoryTelemetryTransport,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> TelemetryEvent {
        let named = await reported(terminal, transport).filter { $0.event == name }
        XCTAssertEqual(named.count, 1, "\(named)", file: file, line: line)
        return try XCTUnwrap(named.first, file: file, line: line)
    }

    private func makeReadyTerminal(
        read outcome: CardReadOutcome = .approved,
        state: String? = nil,
        readFailure: Error? = nil
    ) async throws -> (PayabliTTP, MockTapToPayProvider, InMemoryTelemetryTransport) {
        let provider = MockTapToPayProvider()
        provider.readingResult = readFailure.map { .failure($0) }
            ?? .success(CardReadResult(provider: "mock", encryptedPayload: Data(), outcome: outcome, providerState: state))
        let transport = InMemoryTelemetryTransport()
        let config = try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { "token" })
        let terminal = PayabliTTP(
            config: config,
            provider: provider,
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession(),
            telemetry: transport,
            chargeKeys: keys,
            heldPayments: held
        )
        try await terminal.initialize()
        XCTAssertEqual(terminal.sessionState, .ready, "the fixture itself is broken if this fails")
        return (terminal, provider, transport)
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

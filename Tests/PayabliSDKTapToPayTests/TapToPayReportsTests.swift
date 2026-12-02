@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

/// `initialize` reports once per run it owns: a start, then one ending, carrying none of the text a host's error
/// does.
@available(iOS 16.7, *)
@MainActor
final class TapToPayReportsTests: XCTestCase {
    /// The keys `ttp.initialize.failed` may carry. `error_number` is the code the host was told.
    private static let failedKeys: Set<String> = ["outcome", "code", "duration_ms", "failure_type", "error_number"]
    private static let sentinel = "REASON-SENTINEL"

    override func setUp() {
        super.setUp()
        StubURLProtocol.handler = Self.configHandler(status: 200)
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    func testASuccessfulInitializeReportsAStartAndASuccess() async throws {
        let (ttp, _, _, transport) = try makeTTP()

        try await ttp.initialize()
        await TelemetryRecorders.settled()
        await ttp.session.telemetry.flush()

        let events = await sent(transport).filter { $0.event.hasPrefix("ttp.") && $0.event != "ttp.session.stateChanged" }
        XCTAssertEqual(
            events.map(\.event),
            [
                "ttp.initialize.started", "ttp.attestation.started", "ttp.attestation.succeeded",
                "ttp.device.config.completed", "ttp.initialize.succeeded"
            ]
        )
        let succeeded = try XCTUnwrap(events.last)
        XCTAssertEqual(Set(succeeded.properties.keys), ["duration_ms"])
        XCTAssertNotNil(Int(succeeded.properties["duration_ms"] ?? ""))
    }

    func testAnAttestationRefusalTheSessionRenewsIsSentAtOnce() async throws {
        let (ttp, _, _, transport) = try makeTTP()

        ttp.reports.attestationFailed(PinnedTokenRefusal(), after: .zero)
        await TelemetryRecorders.settled()
        await ttp.session.telemetry.settled()

        let sent = await sent(transport).map(\.event).filter { $0.hasPrefix("ttp.") }
        XCTAssertEqual(sent, ["ttp.attestation.failed"], "a refused batch goes back to the queue, so the failure does not wait")
    }

    func testAnyOtherAttestationFailureIsSentAtOnce() async throws {
        let (ttp, _, _, transport) = try makeTTP()

        ttp.reports.attestationFailed(PayabliTTPError.attestationFailed(reason: Self.sentinel), after: .zero)
        await TelemetryRecorders.settled()

        let sent = await sent(transport).map(\.event).filter { $0.hasPrefix("ttp.") }
        XCTAssertEqual(sent, ["ttp.attestation.failed"])
    }

    func testEveryFailurePathReportsOneFailureWithTheNumberTheHostWasTold() async throws {
        let paths: [(String, (MockTapToPayProvider, MockDeviceAttestationService) -> Void)] = [
            ("eligibility", { provider, _ in
                provider.eligibility = .failure(.readerSetupFailed(reason: Self.sentinel))
            }),
            ("attestation", { _, attestation in
                attestation.attestResult = .failure(PayabliTTPError.attestationFailed(reason: Self.sentinel))
            }),
            ("pending with no registration stored", { _, attestation in
                attestation.attestResult = .failure(PayabliTTPError.devicePendingActivation())
            }),
            ("configure", { provider, _ in
                provider.configureResult = .failure(PayabliTTPError.readerCredentialsUnusable)
            }),
            ("prepare", { provider, _ in
                provider.prepareReaderResult = .failure(PayabliTTPError.readerSetupFailed(reason: Self.sentinel))
            })
        ]

        for (path, arrange) in paths {
            let (ttp, provider, attestation, transport) = try makeTTP()
            arrange(provider, attestation)
            try await assertOneReportedFailure(ttp, transport, path)
        }
    }

    func testAConfigurationTheServiceRefusesReportsOneFailure() async throws {
        StubURLProtocol.handler = Self.configHandler(status: 500)
        let (ttp, _, attestation, transport) = try makeTTP()
        attestation.isAlreadyAttested = true

        try await assertOneReportedFailure(ttp, transport, "config fetch")
    }

    func testADismissedSetupSheetReportsACancelInTheNextBatchAndNoFailure() async throws {
        let (ttp, provider, _, transport) = try makeTTP()
        provider.prepareReaderResult = .failure(PayabliTTPError.readerSetupFailed(
            reason: "\(PayabliTTPError.cancellationReasonPrefix) \(Self.sentinel)"
        ))

        try await initializeToItsEnd(ttp, expecting: .userCancelled)
        await TelemetryRecorders.settled()
        let beforeTheBatch = await sent(transport).map(\.event)
        XCTAssertFalse(beforeTheBatch.contains("ttp.initialize.cancelled"), "a choice waits for the batch")
        await ttp.session.telemetry.flush()

        let events = await sent(transport)
        XCTAssertFalse(events.contains { $0.event == "ttp.initialize.failed" }, "\(events.map(\.event))")
        let cancelled = events.filter { $0.event == "ttp.initialize.cancelled" }
        XCTAssertEqual(cancelled.count, 1)
        XCTAssertEqual(cancelled.first.map { Set($0.properties.keys) }, ["duration_ms"])
        XCTAssertNotNil(Int(cancelled.first?.properties["duration_ms"] ?? ""))
    }

    func testASetupWaitingOnAPersonReportsPendingWithItsStateInTheNextBatch() async throws {
        let paths: [(String, PayabliErrorType, (MockTapToPayProvider, MockDeviceAttestationService) -> Void)] = [
            ("pending_activation", .devicePendingActivation, { _, attestation in
                attestation.pendingRegistration = "dev"
                attestation.attestResult = .failure(PayabliTTPError.devicePendingActivation())
            }),
            ("pending_terms", .termsNotAccepted, { provider, _ in
                provider.prepareReaderResult = .failure(PayabliTTPError.termsNotAccepted)
            })
        ]

        for (state, told, arrange) in paths {
            let (ttp, provider, attestation, transport) = try makeTTP()
            arrange(provider, attestation)

            try await initializeToItsEnd(ttp, expecting: told)
            await TelemetryRecorders.settled()
            let beforeTheBatch = await sent(transport).map(\.event)
            XCTAssertFalse(beforeTheBatch.contains("ttp.initialize.pending"), "\(state): waits for the batch")
            await ttp.session.telemetry.flush()

            let events = await sent(transport)
            XCTAssertFalse(events.contains { $0.event == "ttp.initialize.failed" }, "\(state): \(events.map(\.event))")
            let pending = events.filter { $0.event == "ttp.initialize.pending" }
            XCTAssertEqual(pending.count, 1, state)
            XCTAssertEqual(pending.first?.properties["state"], state)
            XCTAssertEqual(pending.first.map { Set($0.properties.keys) }, ["state", "duration_ms"], state)
        }
    }

    func testAWithdrawnInitializeReportsNoFailure() async throws {
        let (ttp, _, attestation, transport) = try makeTTP()
        attestation.attestResult = .failure(CancellationError())

        do {
            try await ttp.initialize()
            XCTFail("expected a cancellation")
        } catch {}
        await TelemetryRecorders.settled()
        await ttp.session.telemetry.flush()

        let events = await sent(transport)
        XCTAssertFalse(events.contains { $0.event == "ttp.initialize.failed" }, "\(events.map(\.event))")
    }

    func testACallerThatJoinsARunInFlightAddsNoReport() async throws {
        StubURLProtocol.handler = Self.configHandler(status: 500)
        let (ttp, _, attestation, transport) = try makeTTP()
        attestation.isAlreadyAttested = true

        async let first: Void = ttp.initialize()
        async let second: Void = ttp.initialize()
        _ = try? await first
        _ = try? await second
        await TelemetryRecorders.settled()
        await ttp.session.telemetry.flush()

        let events = await sent(transport).map(\.event)
        XCTAssertEqual(events.filter { $0 == "ttp.initialize.started" }.count, 1, "\(events)")
        XCTAssertEqual(events.filter { $0 == "ttp.initialize.failed" }.count, 1, "\(events)")
    }

    func testWorkFinishingAfterASessionOnTheSameEntryPointIsInstalledKeepsTheSessionItStartedUnder() async throws {
        let run = try await initializeWhileAnotherSessionIsInstalled(entryPoint: "first")

        let before = await sent(run.firstTransport).filter { $0.event.hasPrefix("ttp.") && $0.event != "ttp.session.stateChanged" }
        let after = await sent(run.secondTransport).filter { $0.event.hasPrefix("ttp.") && $0.event != "ttp.session.stateChanged" }
        XCTAssertEqual(before.map(\.event), ["ttp.initialize.started", "ttp.attestation.started", "ttp.attestation.succeeded"])
        XCTAssertEqual(
            after.map(\.event),
            ["ttp.device.config.completed", "ttp.initialize.failed"],
            "the end leaves on the installed channel"
        )
        XCTAssertTrue((before + after).allSatisfy { $0.sessionId == run.first.telemetry.sessionId })
        let moves = await sent(run.secondTransport).filter { $0.event == "ttp.session.stateChanged" }
        XCTAssertFalse(moves.isEmpty, "the run's state moves after the install were not reported")
        XCTAssertTrue(
            moves.allSatisfy { $0.sessionId == run.first.telemetry.sessionId },
            "a state move took the installed session's id"
        )
    }

    func testWorkFinishingAfterASessionOnAnotherEntryPointIsInstalledIsNotReportedThere() async throws {
        let run = try await initializeWhileAnotherSessionIsInstalled(entryPoint: "second")

        let before = await sent(run.firstTransport).filter { $0.event.hasPrefix("ttp.") && $0.event != "ttp.session.stateChanged" }
        XCTAssertEqual(before.map(\.event), ["ttp.initialize.started", "ttp.attestation.started", "ttp.attestation.succeeded"])
        XCTAssertTrue(before.allSatisfy { $0.sessionId == run.first.telemetry.sessionId && $0.entry == "first" })
        let installedSinceGotOnlyItsOwnStart = await sent(run.secondTransport).map(\.event)
        XCTAssertEqual(installedSinceGotOnlyItsOwnStart, ["sdk.initialized"])
    }

    func testAReportQueuedBehindASlowSendKeepsTheTimeItWasMade() async throws {
        let transport = HeldTelemetryTransport()
        let client = TelemetryClient(
            configuration: .init(entry: "e", environment: "sandbox"),
            transport: transport,
            sleep: ManualTelemetryClock().sleep,
            lifecycle: ManualAppLifecycle(),
            deviceId: { nil },
            queued: []
        )
        TelemetryRecorders.install(client)
        addTeardownBlock { TelemetryRecorders.clear() }
        let reports = TapToPayReports(session: client.context)

        reports.initializeEnded(PayabliTTPError.readerCredentialsUnusable, after: .milliseconds(5))
        await transport.waitUntilHeld()
        reports.initializeStarted()
        let made = Date()
        try await Task.sleep(for: .milliseconds(200))
        await transport.release()
        await TelemetryRecorders.settled()
        await client.flush()

        let sent = await transport.sent
        let started = try XCTUnwrap(sent.first { $0.event == "ttp.initialize.started" })
        XCTAssertLessThanOrEqual(started.timestamp, made)
    }

    // MARK: - Helpers

    /// Runs `initialize` on a session for entry point "first", and installs another for `entryPoint` while the run
    /// fetches its configuration, so the work has already started under the first.
    private func initializeWhileAnotherSessionIsInstalled(entryPoint: String) async throws
        -> (first: PayabliSession, firstTransport: InMemoryTelemetryTransport, secondTransport: InMemoryTelemetryTransport)
    {
        PayabliSession.resetForTesting()
        addTeardownBlock { PayabliSession.resetForTesting() }
        let firstTransport = InMemoryTelemetryTransport()
        let first = try PayabliSession.install(
            config: PayabliConfig(entryPoint: "first", environment: .sandbox, tokenProvider: { "seed_token" }),
            wiring: SessionWiring(urlSession: StubURLProtocol.makeSession(), telemetryTransport: firstTransport)
        )
        let ttp = PayabliTTP(
            session: first,
            provider: MockTapToPayProvider(),
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0)
        )
        let secondTransport = InMemoryTelemetryTransport()
        let second = InstalledLater()
        let answerConfig = Self.configHandler(status: 200)
        StubURLProtocol.handler = { request in
            guard second.value == nil else { return try answerConfig(request) }
            let delivered = DispatchSemaphore(value: 0)
            Task {
                await TelemetryRecorders.settled()
                delivered.signal()
            }
            _ = delivered.wait(timeout: .now() + 5)
            PayabliSession.resetForTesting()
            second.value = try PayabliSession.install(
                config: PayabliConfig(entryPoint: entryPoint, environment: .sandbox, tokenProvider: { "seed_token" }),
                wiring: SessionWiring(urlSession: StubURLProtocol.makeSession(), telemetryTransport: secondTransport)
            )
            return try answerConfig(request)
        }

        _ = try? await ttp.initialize()
        let installed = try XCTUnwrap(second.value)
        await TelemetryRecorders.settled()
        await first.telemetry.flush()
        await installed.telemetry.flush()
        return (first, firstTransport, secondTransport)
    }

    /// Runs `initialize` to its failure and reads what reached the transport without flushing it, so the
    /// failure's own send is what is proved.
    private func assertOneReportedFailure(
        _ ttp: PayabliTTP,
        _ transport: InMemoryTelemetryTransport,
        _ path: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        var told: TapToPayError?
        do {
            try await ttp.initialize()
            XCTFail("\(path): expected a failure", file: file, line: line)
        } catch {
            told = error as? TapToPayError
        }
        let code = try XCTUnwrap(told?.code, "\(path)", file: file, line: line)
        await TelemetryRecorders.settled()

        let failures = await sent(transport).filter { $0.event == "ttp.initialize.failed" }
        XCTAssertEqual(failures.count, 1, "\(path): sent at once, and once", file: file, line: line)
        guard let failed = failures.first else { return }
        XCTAssertEqual(failed.properties["error_number"], String(code), "\(path)", file: file, line: line)
        XCTAssertEqual(failed.properties["outcome"], "failed", "\(path)", file: file, line: line)
        XCTAssertNotNil(Int(failed.properties["duration_ms"] ?? ""), "\(path)", file: file, line: line)
        XCTAssertTrue(
            Set(failed.properties.keys).isSubset(of: Self.failedKeys),
            "\(path): \(failed.properties.keys.sorted())",
            file: file,
            line: line
        )
        for value in failed.properties.values {
            XCTAssertFalse(value.contains(Self.sentinel), "\(path): \(value)", file: file, line: line)
        }
    }

    private func initializeToItsEnd(
        _ ttp: PayabliTTP,
        expecting type: PayabliErrorType,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        do {
            try await ttp.initialize()
            XCTFail("expected \(type)", file: file, line: line)
        } catch let told as TapToPayError {
            XCTAssertEqual(told.type, type, file: file, line: line)
        }
    }

    private func sent(_ transport: InMemoryTelemetryTransport) async -> [TelemetryEvent] {
        await transport.batches.flatMap { $0 }
    }

    private func makeTTP() throws -> (
        PayabliTTP, MockTapToPayProvider, MockDeviceAttestationService, InMemoryTelemetryTransport
    ) {
        let config = try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { "seed_token" })
        let provider = MockTapToPayProvider()
        let attestation = MockDeviceAttestationService()
        let transport = InMemoryTelemetryTransport()
        let ttp = PayabliTTP(
            config: config,
            provider: provider,
            attestation: attestation,
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession(),
            telemetry: transport
        )
        return (ttp, provider, attestation, transport)
    }

    /// A configuration envelope for any request, or a bare failure status.
    static func configHandler(
        status: Int,
        credentials: [String: String] = ["secretKey": "s", "apiKey": "a", "merchantId": "m", "terminalId": "t"]
    ) -> StubURLProtocol.Handler {
        { request in
            let body: [String: Any] = [
                "responseCode": 1,
                "isSuccess": true,
                "responseData": ["credentials": credentials],
                "paymentToken": "payment_tok"
            ]
            let data = status == 200 ? try JSONSerialization.data(withJSONObject: body) : Data()
            return (HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!, data)
        }
    }
}

/// Holds the first batch until released, so a report can be queued behind a send still in flight.
private actor HeldTelemetryTransport: TelemetryTransport {
    private(set) var sent: [TelemetryEvent] = []
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func send(_ batch: [TelemetryEvent]) async -> TelemetrySendOutcome {
        sent += batch
        guard !released else { return .delivered }
        await withCheckedContinuation { continuation in
            held = continuation
            heldWaiters.forEach { $0.resume() }
            heldWaiters.removeAll()
        }
        return .delivered
    }

    func waitUntilHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiters.append($0) }
    }

    func release() {
        released = true
        held?.resume()
        held = nil
    }
}

/// The session a test installs from inside a running request.
private final class InstalledLater: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PayabliSession?

    var value: PayabliSession? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@testable import PayabliSDKCore
import PayabliSDKTestUtils
import XCTest

/// The session owns one telemetry client, reporting under its own entry point and environment, and a
/// refusal on the telemetry route never touches the credential a payment is using.
final class PayabliSessionTelemetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayabliSession.resetForTesting()
    }

    override func tearDown() {
        PayabliSession.resetForTesting()
        super.tearDown()
    }

    func testTheSessionReportsUnderItsEntryPointAndEnvironment() async throws {
        let transport = InMemoryTelemetryTransport()
        let session = PayabliSession(
            config: try makeConfig(),
            wiring: SessionWiring(urlSession: StubURLProtocol.makeSession(), telemetryTransport: transport),
            sink: SdkStateSink(),
            predecessor: nil
        )

        session.telemetry.record(TelemetryEventName.ttpInitializeStarted)
        await session.telemetry.flush()

        let events = await transport.batches.flatMap { $0 }
        let sent = try XCTUnwrap(events.first { $0.event == "ttp.initialize.started" })
        XCTAssertEqual(sent.entry, "demo")
        XCTAssertEqual(sent.environment, "sandbox")
    }

    func testAnInstalledSessionReportsItsStartFirstWithNoHostCode() async throws {
        let transport = InMemoryTelemetryTransport()
        let session = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))

        session.telemetry.record(TelemetryEventName.ttpInitializeStarted)
        await session.telemetry.flush()

        let events = await transport.batches.flatMap { $0 }
        XCTAssertEqual(events.map(\.event), ["sdk.initialized", "ttp.initialize.started"])
        XCTAssertEqual(events.first?.properties, ["state": "ready"])
        XCTAssertEqual(events.first?.sessionId, session.telemetry.sessionId)
    }

    func testAPublicInitializeAfterAResetReportsThroughTheResetsTransport() async throws {
        let transport = InMemoryTelemetryTransport()
        PayabliSession.resetForTesting(telemetryTransport: transport)

        let session = try await PayabliSession.initialize(config: makeConfig())
        await session.telemetry.flush()

        let events = await transport.batches.flatMap { $0 }
        XCTAssertEqual(events.map(\.event), ["sdk.initialized"])
        XCTAssertEqual(events.first?.sessionId, session.telemetry.sessionId)
    }

    func testARefusedRepeatCallReportsOnlyItsFailureOnTheLiveSession() async throws {
        let transport = InMemoryTelemetryTransport()
        let live = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))

        do {
            try await PayabliSession.initialize(config: makeConfig(entryPoint: "other"))
            XCTFail("a different configuration was accepted")
        } catch {}
        await live.telemetry.settled()

        let events = await transport.batches.flatMap { $0 }
        guard events.map(\.event) == ["sdk.initialized", "sdk.initialize.failed"] else {
            return XCTFail("sent without a flush, because a failure leaves at once: \(events.map(\.event))")
        }
        XCTAssertTrue(events.allSatisfy { $0.sessionId == live.telemetry.sessionId && $0.entry == "demo" })
        let failed = events[1].properties
        XCTAssertEqual(Set(failed.keys), ["outcome", "code", "error_number", "reason", "duration_ms"])
        XCTAssertEqual(failed["outcome"], "refused")
        XCTAssertEqual(failed["code"], "INVALID_CONFIGURATION")
        XCTAssertEqual(failed["error_number"], String(PayabliErrorType.invalidConfiguration.number))
        XCTAssertEqual(failed["reason"], "a session is already initialized with a different configuration")
        XCTAssertNotNil(Int(failed["duration_ms"] ?? ""))
    }

    func testAFailedBuildOfANewSessionIsConvertedAndReportedOnTheInstalledOne() async throws {
        let transport = InMemoryTelemetryTransport()
        let live = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))
        // A finished credential is the state in which an initialize builds a new session.
        live.machine.finish()
        struct Foreign: Error {}

        do {
            _ = try await PayabliSession.initialize(
                config: makeConfig(),
                wiring: SessionWiring(makeSession: { _, _, _ in throw Foreign() })
            )
            XCTFail("the error the session's build threw reached the caller unconverted")
        } catch let failure as PayabliGenericError {
            XCTAssertEqual(failure.type, .unknown)
            XCTAssertEqual(failure.reason, PayabliErrorType.unknown.message)
            XCTAssertNil(failure.detail)
            let redacted = try XCTUnwrap(failure.underlying as? RedactedCause)
            XCTAssertEqual(redacted.originalType, String(reflecting: Foreign.self))
        } catch {
            XCTFail("not the SDK's unknown failure: \(error)")
        }
        XCTAssertTrue(PayabliSession.current === live, "a failed initialize leaves the installed session in place")
        await live.telemetry.settled()

        let events = await transport.batches.flatMap { $0 }
        guard events.map(\.event) == ["sdk.initialized", "sdk.initialize.failed"] else {
            return XCTFail("sent without a flush, because a failure leaves at once: \(events.map(\.event))")
        }
        XCTAssertTrue(events.allSatisfy { $0.sessionId == live.telemetry.sessionId && $0.entry == "demo" })
        let failed = events[1].properties
        XCTAssertEqual(Set(failed.keys), ["outcome", "code", "error_number", "reason", "duration_ms", "failure_type"])
        XCTAssertEqual(failed["outcome"], "failed")
        XCTAssertEqual(failed["code"], "UNKNOWN")
        XCTAssertEqual(failed["error_number"], String(PayabliErrorType.unknown.number))
        XCTAssertEqual(failed["reason"], PayabliErrorType.unknown.message)
        XCTAssertEqual(failed["failure_type"], String(describing: Foreign.self))
        XCTAssertNotNil(Int(failed["duration_ms"] ?? ""))
    }

    func testAFailedBuildReportsABridgedFoundationErrorByItsSwiftType() async throws {
        let transport = InMemoryTelemetryTransport()
        let live = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))
        live.machine.finish()

        _ = try? await PayabliSession.initialize(
            config: makeConfig(),
            wiring: SessionWiring(makeSession: { _, _, _ in throw URLError(.notConnectedToInternet) })
        )
        await live.telemetry.settled()

        let failed = await transport.batches.flatMap { $0 }.last { $0.event == "sdk.initialize.failed" }
        XCTAssertEqual(failed?.properties["failure_type"], "URLError")
    }

    func testARepeatCallThatChangesNothingReportsNothing() async throws {
        let transport = InMemoryTelemetryTransport()
        let live = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))

        let again = try await PayabliSession.initialize(config: makeConfig())
        await live.telemetry.settled()

        XCTAssertTrue(again === live)
        let buffered = await live.telemetry.bufferedCount
        let batches = await transport.batches
        XCTAssertEqual(buffered, 1, "only the start reported at install")
        XCTAssertTrue(batches.isEmpty)
    }

    func testATelemetryRouteThatRefusesEverythingLeavesTheSessionWorking() async throws {
        let transport = InMemoryTelemetryTransport()
        await transport.refuse(true)
        let live = try PayabliSession.install(config: makeConfig(), wiring: SessionWiring(telemetryTransport: transport))
        live.telemetry.record(TelemetryEventName.ttpInitializeFailed, properties: ["outcome": "failed"])
        await live.telemetry.settled()

        let again = try await PayabliSession.initialize(config: makeConfig())

        XCTAssertTrue(again === live)
        let batches = await transport.batches
        XCTAssertEqual(batches.count, 1, "attempted once and not retried")
    }

    func testEveryEventCarriesTheSessionsDeviceIdentifierUnchanged() async throws {
        let transport = InMemoryTelemetryTransport()
        let session = try PayabliSession(
            config: makeConfig(),
            wiring: SessionWiring(
                urlSession: StubURLProtocol.makeSession(),
                deviceIdentity: DeviceIdentity { "0f8d2a1c4b6e4a2f9c3d5e7f8a9b0c1d" },
                telemetryTransport: transport
            ),
            sink: SdkStateSink(),
            predecessor: nil
        )

        await session.telemetry.flush()

        let events = await transport.batches.flatMap { $0 }
        XCTAssertEqual(events.first?.deviceIdHash, session.deviceId)
        XCTAssertEqual(events.first?.deviceIdHash, "0f8d2a1c4b6e4a2f9c3d5e7f8a9b0c1d")
    }

    func testADeviceThatCannotBeIdentifiedReportsNoIdentifier() async throws {
        struct Unreadable: Error {}
        let transport = InMemoryTelemetryTransport()
        let session = try PayabliSession(
            config: makeConfig(),
            wiring: SessionWiring(
                urlSession: StubURLProtocol.makeSession(),
                deviceIdentity: DeviceIdentity { throw Unreadable() },
                telemetryTransport: transport
            ),
            sink: SdkStateSink(),
            predecessor: nil
        )

        await session.telemetry.flush()

        let events = await transport.batches.flatMap { $0 }
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events.first?.deviceIdHash)
    }

    /// The default client posts to the telemetry route through the service, beneath the recovery layer.
    func testATelemetry401SpendsNoRefreshAndLeavesTheCredential() async throws {
        let stub = RecordingStub { request in
            request.url?.path == TelemetryEndpointTransport.defaultPath
                ? (401, Data())
                : (200, Data("{}".utf8))
        }
        stub.install()
        defer { stub.uninstall() }
        let calls = Counter()
        let session = PayabliSession(
            config: try makeConfig(tokenProvider: {
                let call = await calls.increment()
                return "token-\(call)"
            }),
            wiring: SessionWiring(urlSession: StubURLProtocol.makeSession()),
            sink: SdkStateSink(),
            predecessor: nil
        )

        _ = try await session.transport.perform(PayabliRequest(method: .get, path: "/api/v2/before"))
        session.telemetry.record(TelemetryEventName.ttpInitializeFailed)
        // Settled first, so the explicit flush below is its own drain rather than joining the one the
        // failure event already scheduled: the two sends this test asserts are then deterministic.
        await session.telemetry.settled()
        await session.telemetry.flush()
        _ = try await session.transport.perform(PayabliRequest(method: .get, path: "/api/v2/after"))

        let providerCalls = await calls.count
        XCTAssertEqual(providerCalls, 1, "a telemetry 401 must not mint a new token")
        XCTAssertEqual(stub.requests.map { $0.url?.path }, [
            "/api/v2/before", TelemetryEndpointTransport.defaultPath, TelemetryEndpointTransport.defaultPath, "/api/v2/after"
        ], "the refused batch goes back to the queue and the flush after it sends it again")
        XCTAssertEqual(stub.sentTokens, ["token-1", "token-1", "token-1", "token-1"])
        let body = try XCTUnwrap(stub.requests[1].httpBody)
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(envelope["entry"] as? String, "demo")
    }

    private func makeConfig(
        entryPoint: String = "demo",
        tokenProvider: @escaping PayabliTokenRefresh = { "tok" }
    ) throws -> PayabliConfig {
        try PayabliConfig(
            entryPoint: entryPoint,
            environment: .sandbox,
            tokenProvider: tokenProvider
        )
    }
}

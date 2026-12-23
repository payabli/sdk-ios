import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest
#if canImport(PayabliCardReaderCore)
    @testable import PayabliCardReaderCore
#endif

/// A refusal of the key an opening carried keeps a resent key held and its clock unchanged.
@available(iOS 18.0, *)
@MainActor
extension TTPChargeKeyTests {
    /// JSON refusals that name no earlier payment.
    static let stillRunning = #"{"success":false,"error":"IDEMPOTENCY_IN_PROGRESS","message":"Retry shortly.","traceId":"t"}"#
    static let reusedKey = #"{"success":false,"error":"IDEMPOTENCY_KEY_REUSED","message":"Another request.","traceId":"t"}"#

    func testAResendRefusedWithABodyNamingNoEarlierPaymentReportsTheEarlierChargeNotFinished() async throws {
        let refusals = [(409, Self.stillRunning), (409, #"{"isSuccess":false,"responseText":"Conflict"}"#), (422, Self.reusedKey)]
        for (status, body) in refusals {
            Self.wire.reset()
            let (ttp, _) = try await makeReadyTTP(outcome: .indeterminate)
            _ = await failure { try await ttp.charge(paymentDetails: Self.details) }
            Self.wire.initiateStatus = status
            Self.wire.initiateRefusalBody = body

            let refused = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }

            XCTAssertEqual(refused?.code, 3034, "\(status) \(body)")
            XCTAssertEqual(refused?.httpStatus, status, "\(status) \(body)")
            XCTAssertEqual(refused?.capture, .unknown, "\(status) \(body)")
            _ = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }
            XCTAssertEqual(Set(Self.wire.keys).count, 1, "the refused resend released its key: \(status) \(body)")
        }
    }

    func testAResendRefusedWithABodyNamingNoEarlierPaymentDoesNotRestartItsKeysClock() async throws {
        for (status, body) in [(409, Self.stillRunning), (422, Self.reusedKey)] {
            Self.wire.reset()
            let (ttp, _) = try await makeReadyTTP(outcome: .indeterminate)
            _ = await failure { try await ttp.charge(paymentDetails: Self.details) }
            clock.advance(by: .seconds(180))
            Self.wire.initiateStatus = status
            Self.wire.initiateRefusalBody = body
            _ = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }
            clock.advance(by: .seconds(120))
            Self.wire.initiateStatus = 200
            Self.wire.initiateRefusalBody = nil

            _ = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }

            XCTAssertNotEqual(Self.wire.keys[2], Self.wire.keys[0], "a key past the bound was resent: \(status)")
        }
    }

    func testAResendRefusedWithACodeCarriesThatCode() async throws {
        let (ttp, _) = try await makeReadyTTP(outcome: .indeterminate)
        _ = await failure { try await ttp.charge(paymentDetails: Self.details) }
        Self.wire.initiateStatus = 409
        Self.wire.initiateRefusalBody = #"{"isSuccess":false,"code":"X0001","responseText":"Conflict"}"#

        let refused = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }

        XCTAssertEqual(refused?.code, 3034)
        XCTAssertEqual(refused?.rawCode, "X0001")
    }

    func testAnOpenCodeAtA409OrA422OnAResendLeavesTheOutcomeOpenAndKeepsTheKey() async throws {
        for status in [409, 422] {
            for code in ["E9060", "E9999"] {
                Self.wire.reset()
                let (ttp, _) = try await makeReadyTTP(outcome: .indeterminate)
                _ = await failure { try await ttp.charge(paymentDetails: Self.details) }
                Self.wire.initiateStatus = status
                Self.wire.initiateRefusalBody = #"{"code":"\#(code)","reason":"Error"}"#

                let open = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }
                _ = await failure { try await ttp.charge(paymentDetails: Self.details, attempt: .retry) }

                let label = "\(status) \(code)"
                XCTAssertNotNil(open, label)
                XCTAssertNotEqual(open?.code, 3034, "\(label): an open-outcome code decides before the key does")
                XCTAssertEqual(open?.rawCode, code, label)
                XCTAssertEqual(open?.capture, .unknown, label)
                XCTAssertEqual(Set(Self.wire.keys).count, 1, "\(label): the open outcome released its key")
            }
        }
    }

    func testA422OnAFreshKeyIsNotAnEarlierChargeUnfinished() async throws {
        StubURLProtocol.handler = Self.stubHandler
        let provider = MockTapToPayProvider()
        provider.readingResult = Self.read(.approved)
        let telemetry = InMemoryTelemetryTransport()
        let ttp = PayabliTTP(
            config: try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { "seed_token" }),
            provider: provider,
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession(),
            telemetry: telemetry,
            chargeKeys: ChargeKeyStore(now: { [clock] in clock.now })
        )
        try await ttp.initialize()
        Self.wire.initiateStatus = 422
        Self.wire.initiateRefusalBody = Self.reusedKey

        let refused = await failure { try await ttp.charge(paymentDetails: Self.details) }

        XCTAssertEqual(refused?.code, 1017)
        XCTAssertEqual(refused?.httpStatus, 422)
        XCTAssertEqual(refused?.capture, .notCharged)
        await TelemetryRecorders.settled()
        await ttp.session.telemetry.flush()
        let ended = await telemetry.batches.flatMap { $0 }.last { $0.event == "ttp.charge.failed" }
        XCTAssertEqual(ended?.properties["failure_type"], "PayabliGenericError", "a new key's refusal is only the answer")
    }
}

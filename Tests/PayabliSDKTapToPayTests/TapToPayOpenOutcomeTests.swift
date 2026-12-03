import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

/// The opening answered with a code that leaves the outcome open, at any status: the reader is not asked, the outcome
/// is unknown and the key stays held. At 401 nothing is recovered either.
@available(iOS 16.7, *)
@MainActor
final class TapToPayOpenOutcomeTests: XCTestCase {
    private let wire = OpeningWire()

    override func setUp() {
        super.setUp()
        StubURLProtocol.handler = wire.handler
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    func testAnOpeningAnswered401WithAnOpenCodeIsUnknownWithNoRefreshReplayOrRead() async throws {
        for (code, type) in [("E9060", PayabliErrorType.unknown), ("E9999", .serverError)] {
            let (ttp, provider, tokens) = try await makeReadyTTP()
            let issued = tokens.value
            wire.reset(initiate: [(401, Self.open(code, transId: "ttp-open-1")), (200, Self.opened)])

            let failure = try await chargeFailure(ttp)

            XCTAssertEqual(failure.type, type, "\(code): \(failure)")
            XCTAssertEqual(failure.capture, .unknown, code)
            XCTAssertEqual(failure.paymentTransId, "ttp-open-1", code)
            XCTAssertEqual(failure.httpStatus, 401, code)
            XCTAssertEqual(failure.rawCode, code, code)
            XCTAssertEqual(wire.initiateKeys.count, 1, "\(code): no replay")
            XCTAssertEqual(tokens.value, issued, "\(code): the provider is not asked")
            XCTAssertEqual(provider.startReadingCalls, 0, "\(code): the reader is not asked")
            XCTAssertEqual(ttp.sessionState, .ready, "\(code): the session is untouched")
        }
    }

    func testAnOpenCodeNamingNoTransactionIsStillUnknown() async throws {
        let (ttp, _, _) = try await makeReadyTTP()
        wire.reset(initiate: [(401, Self.open("E9060", transId: nil))])

        let failure = try await chargeFailure(ttp)

        XCTAssertEqual(failure.type, .unknown, "\(failure)")
        XCTAssertEqual(failure.capture, .unknown)
        XCTAssertNil(failure.paymentTransId)
    }

    func testAnOpenCodeNamingAnUnaddressablePaymentNamesNone() async throws {
        for transId in ["  ", ".", ".."] {
            let (ttp, _, _) = try await makeReadyTTP()
            wire.reset(initiate: [(401, Self.open("E9060", transId: transId))])

            let failure = try await chargeFailure(ttp)

            XCTAssertEqual(failure.capture, .unknown, "'\(transId)'")
            XCTAssertNil(failure.paymentTransId, "'\(transId)'")
        }
    }

    func testAnOpenCodeWithAnUnreadableReasonStillNamesItsPayment() async throws {
        let (ttp, _, _) = try await makeReadyTTP()
        wire.reset(initiate: [(401, #"{"code":"E9999","reason":{},"data":{"paymentTransId":"ttp-open-1"}}"#)])

        let failure = try await chargeFailure(ttp)

        XCTAssertEqual(failure.capture, .unknown, "\(failure)")
        XCTAssertEqual(failure.paymentTransId, "ttp-open-1")
    }

    func testARetryAfterAnOpenCodeResendsTheHeldKey() async throws {
        for code in ["E9060", "E9999"] {
            let (ttp, _, _) = try await makeReadyTTP()
            wire.reset(initiate: [(401, Self.open(code, transId: "ttp-open-1")), (200, Self.opened)])

            _ = try? await chargeFailure(ttp)
            _ = try await ttp.charge(paymentDetails: Self.details, attempt: .retry)

            XCTAssertEqual(wire.initiateKeys.count, 2, code)
            XCTAssertEqual(wire.initiateKeys[0], wire.initiateKeys[1], "\(code): the retry kept the held key")
        }
    }

    func testAnOpenCodeAtAnyOtherStatusIsUnknownAndKeepsTheKey() async throws {
        for status in [200, 400, 500] {
            for (code, type) in [("E9060", PayabliErrorType.unknown), ("E9999", .serverError)] {
                let label = "\(code) at \(status)"
                let (ttp, provider, _) = try await makeReadyTTP()
                wire.reset(initiate: [(status, Self.open(code, transId: "ttp-open-1")), (200, Self.opened)])

                let failure = try await chargeFailure(ttp)
                _ = try await ttp.charge(paymentDetails: Self.details, attempt: .retry)

                XCTAssertEqual(failure.type, type, "\(label): \(failure)")
                XCTAssertEqual(failure.capture, .unknown, label)
                XCTAssertEqual(failure.paymentTransId, "ttp-open-1", label)
                XCTAssertEqual(failure.httpStatus, status, label)
                XCTAssertEqual(failure.rawCode, code, label)
                XCTAssertEqual(provider.startReadingCalls, 1, "\(label): only the retry asks for a card")
                XCTAssertEqual(wire.initiateKeys.count, 2, label)
                XCTAssertEqual(wire.initiateKeys[0], wire.initiateKeys[1], "\(label): the retry kept the held key")
            }
        }
    }

    // MARK: - Fixtures

    private static let details = PayabliTTPPaymentDetails(amount: 1, currency: .usd)
    private static let opened = #"{"code":"A01","data":{"paymentTransId":"ttp-txn-1"}}"#

    private static func open(_ code: String, transId: String?) -> String {
        let data = transId.map { #"{"paymentTransId":"\#($0)"}"# } ?? "null"
        return #"{"code":"\#(code)","reason":"Unknown","isSuccess":false,"data":\#(data)}"#
    }

    private func makeReadyTTP() async throws -> (PayabliTTP, MockTapToPayProvider, OpeningTokenCount) {
        wire.reset(initiate: [])
        let provider = MockTapToPayProvider()
        let tokens = OpeningTokenCount()
        let config = try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { tokens.next() })
        let ttp = PayabliTTP(
            config: config,
            provider: provider,
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession()
        )
        try await ttp.initialize()
        XCTAssertEqual(ttp.sessionState, .ready, "the fixture itself is broken if this fails")
        return (ttp, provider, tokens)
    }

    private func chargeFailure(_ ttp: PayabliTTP) async throws -> TapToPayError {
        do {
            _ = try await ttp.charge(paymentDetails: Self.details)
        } catch let failure as TapToPayError {
            return failure
        }
        XCTFail("expected the charge to fail")
        throw CancellationError()
    }
}

/// Answers each opening with the next scripted answer, and every other route as a ready session and an approved
/// close; records the key each opening sent.
private final class OpeningWire: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)] = []
    private var keys: [String] = []

    var initiateKeys: [String] {
        lock.withLock { keys }
    }

    func reset(initiate: [(Int, String)]) {
        lock.withLock {
            answers = initiate
            keys = []
        }
    }

    var handler: StubURLProtocol.Handler {
        { [self] request in
            let path = request.url?.path ?? ""
            let (status, body): (Int, String)
            if path.contains("/MoneyIn/initiate") {
                (status, body) = lock.withLock {
                    keys.append(request.value(forHTTPHeaderField: payabliIdempotencyKeyHeader) ?? "")
                    return answers.isEmpty ? (200, #"{"code":"A01","data":{"paymentTransId":"ttp-txn-1"}}"#)
                        : answers.removeFirst()
                }
            } else if path.contains("/MoneyIn/update/") {
                (status, body) = (200, #"{"code":"A01","data":{"paymentTransId":"ttp-txn-1"}}"#)
            } else {
                (status, body) = (200, """
                {"responseCode":1,"isSuccess":true,"paymentToken":"payment_tok",
                 "responseData":{"credentials":{"secretKey":"s","apiKey":"a","merchantId":"m","terminalId":"t"}}}
                """)
            }
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(body.utf8)
            )
        }
    }
}

/// A new token on every call, counting how many the provider issued.
private final class OpeningTokenCount: @unchecked Sendable {
    private let lock = NSLock()
    private var issued = 0

    var value: Int {
        lock.withLock { issued }
    }

    func next() -> String {
        lock.withLock {
            issued += 1
            return "token-\(issued)"
        }
    }
}

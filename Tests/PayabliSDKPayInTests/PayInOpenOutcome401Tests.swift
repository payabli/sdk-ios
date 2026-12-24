@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A money route answered 401 with a code that leaves the outcome open is unsettled: the credential is not refreshed,
/// the request is not replayed and the key stays held.
@MainActor
final class PayInOpenOutcome401Tests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    override func tearDown() {
        PayInKeyStore.process.forgetHeld()
        super.tearDown()
    }

    func testEveryMoneyRouteAnswered401WithAnOpenCodeIsUnsettledWithNoRefreshOrReplay() async throws {
        for (code, type) in Self.openCodes {
            for route in Route.allCases {
                PayInKeyStore.process.forgetHeld()
                let http = SequencedTransport([(401, Self.open(code))])
                let tokens = CountingTokens()
                let (flow, auth) = try Self.flow(over: http, tokens: tokens)

                let error = await failure { try await route.run(on: flow) }

                let label = "\(code) on \(route)"
                let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "\(label): got \(error)")
                XCTAssertEqual(unsettled.type, type, label)
                XCTAssertEqual(unsettled.httpStatus, 401, label)
                XCTAssertEqual(unsettled.rawCode, code, label)
                XCTAssertEqual(unsettled.paymentTransId, "101-open", label)
                XCTAssertEqual(http.sentKeys.count, 1, "\(label): no replay")
                let issued = await tokens.issued
                XCTAssertEqual(issued, 0, "\(label): no provider call")
                XCTAssertNil(auth.terminalFailure, "\(label): the session is untouched")
            }
        }
    }

    func testARetryAfterA401OpenCodeResendsTheHeldKey() async throws {
        for (code, _) in Self.openCodes {
            for route in [Route.capture, .void] {
                PayInKeyStore.process.forgetHeld()
                let http = SequencedTransport([(401, Self.open(code)), (200, Self.approved)])
                let (flow, _) = try Self.flow(over: http, tokens: CountingTokens())

                _ = await failure { try await route.run(on: flow, attempt: .newPayment) }
                try await route.run(on: flow, attempt: .retry)

                XCTAssertEqual(http.sentKeys, ["k1", "k1"], "\(code) on \(route): the retry kept the held key")
            }
        }
    }

    func testA401WithAnyOtherBodyStillRefreshesAndReplaysOnEveryMoneyRoute() async throws {
        for body in [Self.open("E1001"), ""] {
            for route in Route.allCases {
                PayInKeyStore.process.forgetHeld()
                let http = SequencedTransport([(401, body), (200, Self.approved)])
                let tokens = CountingTokens()
                let (flow, _) = try Self.flow(over: http, tokens: tokens)

                try await route.run(on: flow)

                let label = "\(body.isEmpty ? "no body" : body) on \(route)"
                XCTAssertEqual(http.sentKeys.count, 2, "\(label): the request and its replay")
                let issued = await tokens.issued
                XCTAssertGreaterThan(issued, 0, "\(label): the provider is asked for a new token")
            }
        }
    }

    func testAReplayAnswered401WithAnOpenCodeIsUnsettledAndLeavesTheSessionRunning() async throws {
        for (code, type) in Self.openCodes {
            PayInKeyStore.process.forgetHeld()
            let http = SequencedTransport([(401, ""), (401, Self.open(code))])
            let (flow, auth) = try Self.flow(over: http, tokens: CountingTokens())

            let error = await failure { try await Route.capture.run(on: flow) }

            let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "\(code): got \(error)")
            XCTAssertEqual(unsettled.type, type, code)
            XCTAssertEqual(unsettled.paymentTransId, "101-open", code)
            XCTAssertEqual(http.sentKeys.count, 2, "\(code): the request and one replay")
            XCTAssertNil(auth.terminalFailure, "\(code): the session is not finished")
        }
    }

    func testEveryMoneyRouteDeclaresOnlyAnOpenCodeAt401AsAnOpenOutcome() async throws {
        let transport = MockPaymentCaptureTransport(statusCode: 200, responseBody: Self.approved)
        let client = PayInPaymentFlowClient(transport: transport)
        _ = try await client.capture(entryPoint: "entry", request: PayInFixture.request(), idempotencyKey: "k-1")
        _ = try await client.authorize(entryPoint: "entry", request: PayInFixture.request(), idempotencyKey: "k-2")
        _ = try await client.captureAuthorized(Self.authorized, idempotencyKey: "k-3")
        _ = try await client.void(transId: "101-abc", idempotencyKey: "k-4")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, Route.allCases.count)

        for request in requests {
            for (code, _) in Self.openCodes {
                XCTAssertTrue(request.isOpenOutcome(Self.response(401, Self.open(code))), "\(code) on \(request.path)")
                XCTAssertFalse(request.isCallerRefusal(Self.response(401, Self.open(code))), "\(code) on \(request.path)")
            }
            for body in [Self.open("E1001"), Self.open("E9005"), ""] {
                XCTAssertFalse(request.isOpenOutcome(Self.response(401, body)), "\(body) on \(request.path)")
            }
            for status in [200, 400, 409, 500] {
                for (code, _) in Self.openCodes {
                    XCTAssertFalse(request.isOpenOutcome(Self.response(status, Self.open(code))), "\(code) at \(status) on \(request.path)")
                }
            }
        }
    }

    // MARK: - Fixtures

    private static let openCodes: [(String, PayabliErrorType)] = [("E9060", .unknown), ("E9999", .serverError)]

    private static let approved =
        #"{"code":"A0000","reason":"Approved","data":{"paymentTransId":"101-abc","authCode":"A1","referenceId":"r-1"}}"#

    private static let authorized = PayabliPayInAuthorizedRequest(
        transId: "101-abc",
        paymentDetails: PayabliPayInPaymentDetails(totalAmount: 10)
    )

    private static func open(_ code: String) -> String {
        #"{"code":"\#(code)","reason":"Processor","explanation":"The processor did not answer.","data":{"paymentTransId":"101-open"}}"#
    }

    private static func response(_ status: Int, _ body: String) -> PayabliResponse {
        PayabliResponse(statusCode: status, headers: [:], body: Data(body.utf8))
    }

    /// A flow over the transport that recovers a refused credential, as a session builds it.
    private static func flow(over http: SequencedTransport, tokens: CountingTokens) throws -> (PayabliPayIn, PayabliAuth) {
        let config = try PayabliConfig(entryPoint: "entry", environment: .sandbox, tokenProvider: { await tokens.next() })
        let auth = PayabliAuth(config: config, telemetrySession: .of(config))
        let flow = PayabliPayIn(
            entryPoint: "entry",
            environment: .sandbox,
            transport: AuthenticatedTransport(base: http, auth: auth, logger: PayabliLogger(category: .network))
        )
        var minted = 0
        flow.newIdempotencyKey = {
            minted += 1
            return "k\(minted)"
        }
        return (flow, auth)
    }

    private func failure(_ body: () async throws -> Void) async -> any Error {
        await PayInFixture.failure(from: body)
    }

    /// The four money routes, each run through the facade that holds its key.
    private enum Route: CaseIterable, CustomStringConvertible {
        case capture, authorize, captureAuthorized, void

        var description: String {
            switch self {
            case .capture: "capture"
            case .authorize: "authorize"
            case .captureAuthorized: "captureAuthorized"
            case .void: "void"
            }
        }

        @MainActor
        func run(on flow: PayabliPayIn, attempt: PayabliAttempt = .newPayment) async throws {
            switch self {
            case .capture: _ = try await flow.capture(Self.payment(attempt))
            case .authorize: _ = try await flow.authorize(Self.payment(attempt))
            case .captureAuthorized: _ = try await flow.captureAuthorizedTransaction(PayInOpenOutcome401Tests.authorized)
            case .void: _ = try await flow.voidTransaction("101-abc")
            }
        }

        private static func payment(_ attempt: PayabliAttempt) -> PayabliPayInRequest {
            PayabliPayInRequest(
                paymentMethod: .stored(PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: "stored-1")),
                options: PayabliPayInRequestConfiguration(
                    paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                    paymentReference: "p1",
                    attempt: attempt
                )
            )
        }
    }
}

/// Answers each send with the next status and body, marks it as handed off, and records the key it carried.
private final class SequencedTransport: PayabliTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)]
    private var keys: [String] = []

    init(_ answers: [(Int, String)]) {
        self.answers = answers
    }

    var sentKeys: [String] {
        lock.withLock { keys }
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        PayabliSendMark.current?.set()
        let (status, body) = lock.withLock {
            keys.append(request.headers[payabliIdempotencyKeyHeader] ?? "")
            return answers.isEmpty ? (500, "") : answers.removeFirst()
        }
        return PayabliResponse(statusCode: status, headers: [:], body: Data(body.utf8))
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        _ = try await perform(request)
        throw PayabliGenericError(type: .tokenExpired, reason: "not answered in this test")
    }
}

/// A new token on every call, counting how many the provider issued.
private actor CountingTokens {
    private(set) var issued = 0

    func next() -> String {
        issued += 1
        return "token-\(issued)"
    }
}

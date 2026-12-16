@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A refusal of the key a payment carried keeps a resent key held and its clock unchanged.
@MainActor
extension PayInHeldKeyTests {
    /// A JSON refusal that names no earlier payment.
    static let stillRunning = #"{"success":false,"error":"IDEMPOTENCY_IN_PROGRESS","message":"A request with this idempotency key is still running. Retry shortly.","traceId":"t"}"#
    /// Another JSON refusal that names no earlier payment.
    static let reusedKey = #"{"success":false,"error":"IDEMPOTENCY_KEY_REUSED","message":"This idempotency key was already used with a different request.","traceId":"t"}"#

    func testAKeyStillRunningIsRefusedOnEveryRouteAndKept() async throws {
        let routes: [(String, (PayabliPayIn) async throws -> PayabliPayInResult)] = [
            ("capture", { try await $0.capture(self.request(.retry)) }),
            ("authorize", { try await $0.authorize(self.request(.retry)) }),
            ("capture of an authorization", { try await $0.captureAuthorizedTransaction(self.authorized("t-1")) }),
            ("void", { try await $0.voidTransaction("t-1") })
        ]
        for (route, send) in routes {
            PayInKeyStore.process.forgetHeld()
            let flow = makeFlow(prefix: "k")
            transport.script = [.lost, .conflict(Self.stillRunning), .approved]
            _ = await failure { try await send(flow) }

            let refused = await failure { try await send(flow) }
            _ = try await send(flow)

            XCTAssertEqual(PayInFixture.interruption(refused)?.type, .retryRefused, route)
            XCTAssertEqual(transport.sentKeys.suffix(3), ["k1", "k1", "k1"], "the refusal let the key go: \(route)")
        }
    }

    func testAKeyStillRunningRestartsNothingAndItsKeyStillAgesOut() async throws {
        transport.script = [.lost, .conflict(Self.stillRunning), .approved]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        clock.advance(by: payabliIdempotencyKeyMaxAge - .seconds(1))
        _ = await failure { try await self.flow.capture(self.request(.retry)) }
        clock.advance(by: .seconds(1))
        _ = try await flow.capture(request(.retry))

        XCTAssertEqual(transport.sentKeys, ["k1", "k1", "k2"])
    }

    func testAKeyReusedWithAnotherBodyIsARefusedRetryAndKeepsItsKeyAndClock() async throws {
        transport.script = [.lost, .unprocessable(Self.reusedKey), .approved]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        clock.advance(by: payabliIdempotencyKeyMaxAge - .seconds(1))
        let refused = await failure { try await self.flow.capture(self.request(.retry)) }
        clock.advance(by: .seconds(1))
        _ = try await flow.capture(request(.retry))

        XCTAssertEqual(PayInFixture.interruption(refused)?.type, .retryRefused)
        XCTAssertEqual((refused as? any PayabliError)?.httpStatus, 422)
        XCTAssertEqual(transport.sentKeys, ["k1", "k1", "k2"], "the refusal restarted the key's clock")
    }

    func testA422OnANewKeyIsNotARefusedRetry() async throws {
        transport.script = [.unprocessable(Self.reusedKey), .approved]

        let answered = await failure { try await self.flow.capture(self.request(.newPayment)) }
        _ = try await flow.capture(request(.retry))

        XCTAssertNotEqual(PayInFixture.interruption(answered)?.type, .retryRefused)
        XCTAssertEqual((answered as? any PayabliError)?.httpStatus, 422)
        XCTAssertEqual(transport.sentKeys, ["k1", "k1"])
    }

    /// A 422 whose body reads as a decline.
    static let declinedAt422 = #"{"code":"D0001","reason":"Declined","explanation":"Declined by the issuer."}"#

    func testA422ReadingAsADeclineOnAResentKeyIsARefusedRetryAndKeepsTheKey() async throws {
        transport.script = [.lost, .unprocessable(Self.declinedAt422), .approved]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        let refused = await failure { try await self.flow.capture(self.request(.retry)) }
        _ = try await flow.capture(request(.retry))

        let error = refused as? any PayabliError
        XCTAssertEqual(PayInFixture.interruption(refused)?.type, .retryRefused)
        XCTAssertEqual(error?.httpStatus, 422)
        XCTAssertEqual(error?.rawCode, "D0001")
        XCTAssertEqual(error?.detail, "Declined by the issuer.")
        XCTAssertEqual(transport.sentKeys, ["k1", "k1", "k1"], "the refusal let the key go")
    }

    func testA422ReadingAsADeclineOnANewKeyIsTheDeclineAndForgetsTheKey() async throws {
        transport.script = [.unprocessable(Self.declinedAt422), .approved]

        let answered = await failure { try await self.flow.capture(self.request(.newPayment)) }
        _ = try await flow.capture(request(.retry))

        XCTAssertTrue(answered is PayabliPayInError.Refused, "\(String(describing: answered))")
        XCTAssertEqual((answered as? any PayabliError)?.httpStatus, 422)
        XCTAssertEqual(transport.sentKeys, ["k1", "k2"])
    }

    func testARefusedRetryCarriesTheRefusingAnswersCodeAndTransaction() async {
        transport.script = [.lost, .conflict(#"{"code":"X0001","reason":"Busy","data":{"paymentTransId":"trans-0"}}"#)]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        let refused = await failure { try await self.flow.capture(self.request(.retry)) }

        let unsettled = refused as? PayabliPayInError.Unsettled
        XCTAssertEqual(unsettled?.type, .retryRefused)
        XCTAssertEqual(unsettled?.httpStatus, 409)
        XCTAssertEqual(unsettled?.rawCode, "X0001")
        XCTAssertEqual(unsettled?.detail, "Busy")
        XCTAssertEqual(unsettled?.paymentTransId, "trans-0")
    }

    func testAnOpenCodeAtA409OnAResentKeyLeavesTheOutcomeOpenAndKeepsTheKey() async throws {
        transport.script = [.lost, .conflict(#"{"code":"E9999","reason":"Error"}"#), .approved]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        let open = await failure { try await self.flow.capture(self.request(.retry)) }
        _ = try await flow.capture(request(.retry))

        XCTAssertEqual(PayInFixture.interruption(open)?.type, .serverError)
        XCTAssertEqual(transport.sentKeys, ["k1", "k1", "k1"])
    }
}

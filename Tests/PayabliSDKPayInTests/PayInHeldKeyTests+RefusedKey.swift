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

    /// A resend on each money route: a declared retry, or a repeat on the same transaction.
    private var retries: [(String, (PayabliPayIn) async throws -> PayabliPayInResult)] {
        [
            ("capture", { try await $0.capture(self.request(.retry)) }),
            ("authorize", { try await $0.authorize(self.request(.retry)) }),
            ("capture of an authorization", { try await $0.captureAuthorizedTransaction(self.authorized("t-1")) }),
            ("void", { try await $0.voidTransaction("t-1") })
        ]
    }

    func testAKeyStillRunningIsRefusedOnEveryRouteAndKept() async throws {
        for (route, send) in retries {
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

    /// The steps that answer `body` at each status a refused key is answered with.
    private static func keyRefusalStatuses(_ body: String) -> [(Int, ScriptedTransport.Step)] {
        [(409, .conflict(body)), (422, .unprocessable(body))]
    }

    private static func refusal(_ code: String) -> String {
        #"{"code":"\#(code)","reason":"Declined","explanation":"Declined by the issuer."}"#
    }

    func testAPayerRefusalAtA409OrA422OnAResentKeyIsTheDeclineAndReleasesTheKey() async throws {
        for (route, send) in retries {
            for code in ["D0001", "E9005", "E9051"] {
                for (status, step) in Self.keyRefusalStatuses(Self.refusal(code)) {
                    PayInKeyStore.process.forgetHeld()
                    let flow = makeFlow(prefix: "k")
                    transport.script = [.lost, step, .approved]
                    _ = await failure { try await send(flow) }

                    let answered = await failure { try await send(flow) }
                    _ = try await send(flow)

                    let label = "\(route) \(code) at \(status)"
                    let refused = answered as? PayabliPayInError.Refused
                    XCTAssertNotNil(refused, "\(label): \(String(describing: answered))")
                    XCTAssertEqual(refused?.httpStatus, status, label)
                    XCTAssertEqual(refused?.rawCode, code, label)
                    XCTAssertEqual(refused?.reason, "Declined by the issuer.", label)
                    XCTAssertEqual(transport.sentKeys.suffix(3), ["k1", "k1", "k2"], "the decline kept the key: \(label)")
                }
            }
        }
    }

    func testADeclineAtA409OrA422OnANewKeyIsTheDeclineAndForgetsTheKey() async throws {
        for (status, step) in Self.keyRefusalStatuses(Self.refusal("D0001")) {
            PayInKeyStore.process.forgetHeld()
            let flow = makeFlow(prefix: "k")
            transport.script = [step, .approved]

            let answered = await failure { try await flow.capture(self.request(.newPayment)) }
            _ = try await flow.capture(request(.retry))

            XCTAssertTrue(answered is PayabliPayInError.Refused, "\(status): \(String(describing: answered))")
            XCTAssertEqual((answered as? any PayabliError)?.httpStatus, status)
            XCTAssertEqual(transport.sentKeys.suffix(2), ["k1", "k2"], "\(status)")
        }
    }

    func testAnOpenCodeAtA409OrA422OnAResentKeyLeavesTheOutcomeOpenAndKeepsTheKey() async throws {
        for (route, send) in retries {
            for (code, type) in [("E9060", PayabliErrorType.unknown), ("E9999", .serverError)] {
                for (status, step) in Self.keyRefusalStatuses(Self.refusal(code)) {
                    PayInKeyStore.process.forgetHeld()
                    let flow = makeFlow(prefix: "k")
                    transport.script = [.lost, step, .approved]
                    _ = await failure { try await send(flow) }

                    let open = await failure { try await send(flow) }
                    _ = try await send(flow)

                    let label = "\(route) \(code) at \(status)"
                    XCTAssertEqual(PayInFixture.interruption(open)?.type, type, label)
                    XCTAssertEqual((open as? any PayabliError)?.httpStatus, status, label)
                    XCTAssertEqual(transport.sentKeys.suffix(3), ["k1", "k1", "k1"], label)
                }
            }
        }
    }

    func testAnApprovedBodyAtA422OnAResentKeyIsARefusedRetryAndKeepsTheKey() async throws {
        transport.script = [.lost, .unprocessable(#"{"code":"A0000","reason":"Approved"}"#), .approved]

        _ = await failure { try await self.flow.capture(self.request(.newPayment)) }
        let refused = await failure { try await self.flow.capture(self.request(.retry)) }
        _ = try await flow.capture(request(.retry))

        XCTAssertEqual(PayInFixture.interruption(refused)?.type, .retryRefused)
        XCTAssertEqual(transport.sentKeys, ["k1", "k1", "k1"])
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
}

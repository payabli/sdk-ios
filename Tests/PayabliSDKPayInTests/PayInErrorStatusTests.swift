@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A card-not-present failure read from an answer carries that answer's status and the service's code.
@MainActor
final class PayInErrorStatusTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    // MARK: - Capture

    func testARefusedPaymentCarriesTheAnswersStatusAndCode() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
            statusCode: 402,
            responseBody: #"{"code":"D0200","reason":"Insufficient Funds","data":null,"token":null}"#
        ))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-1") }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.httpStatus, 402)
        XCTAssertEqual(refused.rawCode, "D0200")
    }

    func testACaptureAnswered402IsRefusedWhateverItsCode() async throws {
        let cases: [(body: String, rawCode: String?)] = [
            (#"{"code":"E1001","reason":"Declined","data":null,"token":null}"#, "E1001"),
            (#"{"reason":"Declined"}"#, nil),
            ("", nil)
        ]
        for (index, answer) in cases.enumerated() {
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 402, responseBody: answer.body))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-402-\(index)")
            }

            let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "body \(answer.body): got \(error)")
            XCTAssertEqual(refused.type, .paymentDeclined, "body \(answer.body)")
            XCTAssertEqual(refused.httpStatus, 402, "body \(answer.body)")
            XCTAssertEqual(refused.rawCode, answer.rawCode, "body \(answer.body)")
        }
    }

    func testA402IsRefusedWhenItsBodyNamesAnApprovalOrAnotherStatus() async throws {
        let bodies = [
            #"{"code":"A0000","reason":"Approved","data":null,"token":null}"#,
            #"{"isSuccess":false,"responseText":"Declined","responseCode":5001}"#,
            #"{"status":400,"reason":"Declined"}"#
        ]
        for (index, body) in bodies.enumerated() {
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 402, responseBody: body))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-402-b\(index)")
            }

            let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "body \(body): got \(error)")
            XCTAssertEqual(refused.type, .paymentDeclined, "body \(body)")
            XCTAssertEqual(refused.httpStatus, 402, "body \(body)")
        }
    }

    func testAnApprovedBodyAt400IsAValidationError() async {
        let (error, retryKeys) = await Self.answered(400, with: Self.approvedBody)

        XCTAssertEqual(error.type, .validation)
        XCTAssertEqual(error.httpStatus, 400)
        XCTAssertEqual(error.rawCode, "A0000")
        XCTAssertEqual(retryKeys, ["k1", "k2"], "a validation error is an answer, so its key is released")
    }

    func testAnApprovedBodyAt422LeavesTheOutcomeUnknownAndHoldsTheKey() async throws {
        let (error, retryKeys) = await Self.answered(422, with: Self.approvedBody)

        let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "got \(error)")
        XCTAssertEqual(unsettled.type, .unknown)
        XCTAssertEqual(unsettled.httpStatus, 422)
        XCTAssertEqual(unsettled.paymentTransId, "trans-1")
        XCTAssertEqual(retryKeys, ["k1", "k1"])
    }

    func testAnApprovedBodyAt500LeavesTheOutcomeUnknownAndHoldsTheKey() async throws {
        let (error, retryKeys) = await Self.answered(500, with: Self.approvedBody)

        let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "got \(error)")
        XCTAssertEqual(unsettled.type, .serverError)
        XCTAssertEqual(unsettled.httpStatus, 500)
        XCTAssertEqual(unsettled.paymentTransId, "trans-1")
        XCTAssertEqual(retryKeys, ["k1", "k1"])
    }

    func testAnApprovalIsReadWhateverTypeItsTokenFieldHas() async throws {
        for token in ["42", "null", #""text""#, #"{"id":1}"#] {
            let body = #"{"code":"A0000","reason":"Approved","explanation":"Paid","action":"None","#
                + #""data":{"paymentTransId":"trans-1"},"token":\#(token)}"#
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 200, responseBody: body))

            let result = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-token")

            XCTAssertEqual(result.code, "A0000", token)
            XCTAssertEqual(result.reason, "Approved", token)
            XCTAssertEqual(result.explanation, "Paid", token)
            XCTAssertEqual(result.action, "None", token)
            XCTAssertEqual(result.transaction?.paymentTransId, "trans-1", token)
        }
    }

    func testA2xxWhoseCodeIsNeitherAnApprovalNorDecidedIsAnError() async throws {
        for code in ["E7018", "E4001", "a0000", ""] {
            let body = #"{"code":"\#(code)","reason":"Refused","explanation":"Why","action":"Fix it","data":{"paymentTransId":"trans-1"}}"#
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 200, responseBody: body))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-neither")
            }

            let open = try XCTUnwrap(error as? PayInOpenOutcome, "\(code): got \(error)")
            let service = try XCTUnwrap(open.cause as? PayabliPayInError.ServiceError, "\(code): got \(open.cause)")
            XCTAssertEqual(service.failure.code, code)
            XCTAssertEqual(service.failure.reason, "Refused", code)
            XCTAssertEqual(service.failure.explanation, "Why", code)
            XCTAssertEqual(service.failure.action, "Fix it", code)
            XCTAssertEqual(service.httpStatus, 200, code)
        }
    }

    private static let approvedBody = #"{"code":"A0000","reason":"Approved","data":{"paymentTransId":"trans-1"}}"#

    /// What a capture answered `status` with `body` fails with, and the keys it and a declared retry sent.
    private static func answered(_ status: Int, with body: String) async -> (any PayabliError, [String]) {
        let transport = RecordingIdempotencyTransport(body: Data(body.utf8), status: status)
        let flow = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)
        var minted = 0
        flow.newIdempotencyKey = {
            minted += 1
            return "k\(minted)"
        }
        func payment(_ attempt: PayabliAttempt) -> PayabliPayInRequest {
            PayabliPayInRequest(
                paymentMethod: .stored(PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: "stored-1")),
                options: PayabliPayInRequestConfiguration(
                    paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                    paymentReference: "p1",
                    attempt: attempt
                )
            )
        }
        let first = await PayInFixture.failure(from: { _ = try await flow.capture(payment(.newPayment)) })
        _ = try? await flow.capture(payment(.retry))
        return (first as? any PayabliError ?? PayabliGenericError(type: .sdkInternalError, reason: "\(first)"), transport.sentKeys)
    }

    func testAnOlderEnvelopesDeclineAt402CarriesItsResponseCode() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
            statusCode: 402,
            responseBody: #"{"isSuccess":false,"responseText":"Declined","responseCode":5001}"#
        ))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-legacy") }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.rawCode, "5001")
    }

    func testAnOlderEnvelopesCodeIsItsResponseCodeAndNeverItsNestedResult() async throws {
        let answers: [(body: String, rawCode: String?)] = [
            (#"{"isSuccess":false,"responseText":"Declined","responseCode":5001,"responseData":{"resultCode":3}}"#, "5001"),
            (#"{"isSuccess":false,"responseText":"Declined","responseData":{"resultCode":3}}"#, nil)
        ]
        for answer in answers {
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
                statusCode: 402,
                responseBody: answer.body
            ))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-nested")
            }

            let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "body \(answer.body): got \(error)")
            XCTAssertEqual(refused.rawCode, answer.rawCode, "body \(answer.body)")
            XCTAssertEqual(refused.failure.code, answer.rawCode, "body \(answer.body)")
        }
    }

    func testARefusalNamesTheTransactionItsAnswerNamed() async throws {
        let answers: [(status: Int, body: String)] = [
            (402, #"{"code":"D0200","reason":"Insufficient Funds","data":{"paymentTransId":" trans-402 "}}"#),
            (200, #"{"code":"D0329","reason":"Declined","data":{"paymentTransId":" trans-402 "}}"#),
            (400, #"{"code":"E9005","reason":"Blocked","data":{"paymentTransId":" trans-402 "}}"#),
            (402, #"{"reason":"Declined","data":{"paymentTransId":" trans-402 "}}"#)
        ]
        for (index, answer) in answers.enumerated() {
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
                statusCode: answer.status,
                responseBody: answer.body
            ))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-tx-\(index)")
            }

            let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "\(answer.status): got \(error)")
            XCTAssertEqual(refused.failure.paymentTransId, "trans-402", "\(answer.status)")
        }
    }

    func testAServiceErrorNamesTheTransactionItsAnswerNamed() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
            statusCode: 403,
            responseBody: #"{"code":"E4003","reason":"Forbidden","data":{"paymentTransId":"trans-403"}}"#
        ))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-tx-s") }

        let service = try XCTUnwrap(error as? PayabliPayInError.ServiceError, "got \(error)")
        XCTAssertEqual(service.failure.paymentTransId, "trans-403")
    }

    func testARefusalNamingNoTransactionOrABlankOneCarriesNone() async throws {
        let bodies = [
            #"{"code":"D0200","reason":"Insufficient Funds","data":null}"#,
            #"{"code":"D0200","reason":"Insufficient Funds","data":{"paymentTransId":"  "}}"#
        ]
        for (index, body) in bodies.enumerated() {
            let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 402, responseBody: body))

            let error = await failure {
                _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-tx-n\(index)")
            }

            let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "body \(body): got \(error)")
            XCTAssertNil(refused.failure.paymentTransId, "body \(body)")
        }
    }

    func testAnAuthorizationAnswered402WithNoDeclineCodeIsRefused() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
            statusCode: 402,
            responseBody: #"{"code":"E1001","reason":"Declined","data":null,"token":null}"#
        ))

        let error = await failure { _ = try await client.authorize(entryPoint: "entry", request: Self.request, idempotencyKey: "k-402-a") }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.type, .paymentDeclined)
        XCTAssertEqual(refused.httpStatus, 402)
        XCTAssertEqual(refused.rawCode, "E1001")
    }

    func testA402WhoseCodeLeavesTheOutcomeOpenIsUnsettledNeverRefused() async throws {
        let answers: [(code: String, type: PayabliErrorType)] = [("E9060", .unknown), ("E9999", .serverError)]
        for answer in answers {
            for route in ["capture", "authorize"] {
                let body = #"{"code":"\#(answer.code)","reason":"Unknown","data":{"paymentTransId":"trans-open"}}"#
                let transport = RecordingIdempotencyTransport(body: Data(body.utf8), status: 402)
                let flow = PayInFixture.makeFlow(transport: transport, key: "k-open-\(answer.code)-\(route)")

                let error = await PayInFixture.failure(from: {
                    if route == "capture" {
                        _ = try await flow.capture(PayInFixture.request(cardOnly: true))
                    } else {
                        _ = try await flow.authorize(PayInFixture.request(cardOnly: true))
                    }
                })

                let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "\(answer.code) \(route): got \(error)")
                XCTAssertEqual(unsettled.type, answer.type, "\(answer.code) \(route)")
                XCTAssertEqual(unsettled.httpStatus, 402, "\(answer.code) \(route)")
                XCTAssertEqual(unsettled.rawCode, answer.code, "\(answer.code) \(route)")
                XCTAssertEqual(unsettled.paymentTransId, "trans-open", "\(answer.code) \(route)")
                XCTAssertEqual(RedactedCause.simpleName(unsettled.redactedCause.originalType), "ServiceError", "\(answer.code) \(route)")
            }
        }
    }

    func testA402WhoseOtherFieldsCannotBeReadKeepsItsCode() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(
            statusCode: 402,
            responseBody: #"{"code":"E1001","reason":42,"data":{"paymentTransId":"trans-bad"}}"#
        ))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-bad") }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.httpStatus, 402)
        XCTAssertEqual(refused.rawCode, "E1001")
        XCTAssertEqual(refused.failure.paymentTransId, "trans-bad")
    }

    func testA402WhoseOtherFieldsCannotBeReadStillLeavesAnOpenCodeOpen() async throws {
        let body = #"{"code":"E9060","reason":42,"data":{"paymentTransId":"trans-bad"}}"#
        let flow = PayInFixture.makeFlow(transport: RecordingIdempotencyTransport(body: Data(body.utf8), status: 402), key: "k-bad-open")

        let error = await PayInFixture.failure(from: { _ = try await flow.capture(PayInFixture.request(cardOnly: true)) })

        let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "got \(error)")
        XCTAssertEqual(unsettled.type, .unknown)
        XCTAssertEqual(unsettled.rawCode, "E9060")
        XCTAssertEqual(unsettled.paymentTransId, "trans-bad")
    }

    func testAServiceErrorAnswered402WithAnOpenCodeIsTypedByTheCode() {
        let cases: [(code: String, type: PayabliErrorType)] = [("E9060", .unknown), ("E9999", .serverError), ("E1001", .paymentDeclined)]
        for answer in cases {
            let failure = PayabliPayInFailure(code: answer.code, httpStatusCode: 402)

            XCTAssertEqual(PayabliPayInError.ServiceError(failure: failure).type, answer.type, answer.code)
        }
    }

    func testAServiceErrorBuiltFromACodeIsADeclineOnlyForADCode() {
        for code in ["E9005", "E9051"] {
            let failure = PayabliPayInFailure(code: code, httpStatusCode: 400)
            XCTAssertEqual(PayabliPayInError.ServiceError(failure: failure).type, .validation, code)
        }
        let decline = PayabliPayInFailure(code: "D0200", httpStatusCode: 400)
        XCTAssertEqual(PayabliPayInError.ServiceError(failure: decline).type, .paymentDeclined)
    }

    func testACaptureAnswerThatCannotBeReadIsUndecodableAtItsStatus() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 200, responseBody: "not json"))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-2") }

        let open = try XCTUnwrap(error as? PayInOpenOutcome, "got \(error)")
        let undecodable = try XCTUnwrap(open.cause as? PayabliPayInError.Undecodable, "got \(open.cause)")
        XCTAssertEqual(undecodable.httpStatus, 200)
        XCTAssertNil(undecodable.rawCode)
    }

    func testATransactionReadThatCannotBeReadKeepsItsStatus() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 200, responseBody: "not json"))

        let error = await failure { _ = try await client.details(transId: "trans-1") }

        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .decodingError)
        XCTAssertEqual(payabli.httpStatus, 200)
        XCTAssertNil(payabli.rawCode)
    }

    func testATransactionTheCallerMayNotReadCarriesItsStatusAndCode() async throws {
        let client = PayInPaymentFlowClient(
            transport: MockPaymentCaptureTransport(statusCode: 401, responseBody: #"{"responseCode":9001}"#)
        )

        let error = await failure { _ = try await client.details(transId: "trans-1") }

        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .permissionDenied)
        XCTAssertEqual(payabli.httpStatus, 401)
        XCTAssertEqual(payabli.rawCode, "9001")
    }

    func testATransactionNotVisibleCarriesItsStatusAndCode() async throws {
        let client = PayInPaymentFlowClient(
            transport: MockPaymentCaptureTransport(statusCode: 400, responseBody: #"{"responseCode":7001}"#)
        )

        let error = await failure { _ = try await client.details(transId: "trans-1") }

        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .transactionNotFound)
        XCTAssertEqual(payabli.httpStatus, 400)
        XCTAssertEqual(payabli.rawCode, "7001")
    }

    func testAPascalCaseReadRefusalCarriesItsCode() async throws {
        for (status, code, type) in [(401, 9001, PayabliErrorType.permissionDenied), (400, 7001, .transactionNotFound)] {
            let client = PayInPaymentFlowClient(
                transport: MockPaymentCaptureTransport(statusCode: status, responseBody: #"{"ResponseCode":\#(code)}"#)
            )

            let error = await failure { _ = try await client.details(transId: "trans-1") }

            let payabli = try XCTUnwrap(error as? any PayabliError)
            XCTAssertEqual(payabli.type, type)
            XCTAssertEqual(payabli.httpStatus, status)
            XCTAssertEqual(payabli.rawCode, String(code))
        }
    }

    func testAnUnclassifiedStatusOnACaptureLeavesTheOutcomeOpenWithItsStatusAndCode() async throws {
        let transport = RecordingIdempotencyTransport(body: Data(#"{"code":"E1001"}"#.utf8), status: 418)
        let flow = PayInFixture.makeFlow(transport: transport, key: "reserved-418")

        let error = await PayInFixture.failure(from: { _ = try await flow.capture(PayInFixture.request()) })

        let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "got \(error)")
        XCTAssertEqual(unsettled.type, .unknown)
        XCTAssertEqual(unsettled.httpStatus, 418)
        XCTAssertEqual(unsettled.rawCode, "E1001")
    }

    func testAServerErrorNamingACodeOnACaptureIsUnsettledWithThatStatusAndCode() async throws {
        let transport = RecordingIdempotencyTransport(body: Data(#"{"code":"E5001","title":"Bad gateway"}"#.utf8), status: 502)
        let flow = PayInFixture.makeFlow(transport: transport, key: "reserved-502")

        let error = await PayInFixture.failure(from: { _ = try await flow.capture(PayInFixture.request()) })

        let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "got \(error)")
        XCTAssertEqual(unsettled.httpStatus, 502)
        XCTAssertEqual(unsettled.rawCode, "E5001")
    }

    func testARefusedKeyAnsweredWithoutABodyIsAConflictAtItsStatusWithNoCode() async throws {
        let client = PayInPaymentFlowClient(transport: MockPaymentCaptureTransport(statusCode: 409, responseBody: ""))

        let error = await failure { _ = try await client.capture(entryPoint: "entry", request: Self.request, idempotencyKey: "k-3") }

        let open = try XCTUnwrap(error as? PayInOpenOutcome, "got \(error)")
        let conflict = try XCTUnwrap(open.cause as? PayabliGenericError, "got \(open.cause)")
        XCTAssertEqual(conflict.type, .conflict)
        XCTAssertEqual(conflict.httpStatus, 409)
        XCTAssertNil(conflict.rawCode)
    }

    // MARK: - Storing a method

    func testAStoreWithThePayerRefusedIsADeclineCarryingItsStatusAndCode() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"isSuccess":false,"responseText":"Blocked","responseCode":9005}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.type, .paymentDeclined)
        XCTAssertEqual(refused.httpStatus, 400)
        XCTAssertEqual(refused.rawCode, "9005")
    }

    func testAStoreWithThePayerRefusedWithNoTextIsStillADecline() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"responseCode":9005}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.httpStatus, 400)
        XCTAssertEqual(refused.rawCode, "9005")
    }

    func testAStoreWithThePayerRefusedIsADeclineWhicheverFieldNamesTheCode() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"code":"E1001","responseCode":9005,"responseText":"Blocked"}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.httpStatus, 400)
        XCTAssertEqual(refused.rawCode, "9005")
    }

    func testAStoreWithThePayerRefusedInResponseCodeWithNoTextIsStillADecline() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"code":"E1001","responseCode":9005}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        let refused = try XCTUnwrap(error as? PayabliPayInError.Refused, "got \(error)")
        XCTAssertEqual(refused.httpStatus, 400)
        XCTAssertEqual(refused.rawCode, "9005")
    }

    func testAStoreBadRequestWithNoTextKeepsItsCode() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"responseCode":9001}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .validation)
        XCTAssertEqual(payabli.rawCode, "9001")
    }

    func testAnyOtherBadRequestOnAStoreStaysAValidationErrorWithItsStatusAndCode() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: #"{"isSuccess":false,"responseText":"Bad card","responseCode":9001}"#
        ))

        let error = await failure { _ = try await client.addMethod(entryPoint: "entry", paymentMethod: .card(Self.card)) }

        XCTAssertNil(error as? PayabliPayInError.Refused)
        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .validation)
        XCTAssertEqual(payabli.httpStatus, 400)
        XCTAssertEqual(payabli.rawCode, "9001")
    }

    func testAnOpenCodeLeavesTheOutcomeOpenOnEveryMoneyRouteWhateverTheStatus() async throws {
        let codes: [(code: String, type: PayabliErrorType)] = [("E9060", .unknown), ("E9999", .serverError)]
        let routes = ["capture", "authorize", "captureAuthorized", "void"]
        for answer in codes {
            for status in [400, 424, 500] {
                for route in routes {
                    let label = "\(answer.code) \(status) \(route)"
                    let body = #"{"code":"\#(answer.code)","reason":"Timeout threshold with processor exceeded.","#
                        + #""explanation":"Transaction may have been successful on processor.","data":{"paymentTransId":"trans-open"}}"#
                    let transport = RecordingIdempotencyTransport(body: Data(body.utf8), status: status)
                    let flow = PayInFixture.makeFlow(transport: transport, key: "k-\(label)")

                    let error = await PayInFixture.failure(from: { try await Self.send(route, transId: "t-\(label)", on: flow) })

                    let unsettled = try XCTUnwrap(error as? PayabliPayInError.Unsettled, "\(label): got \(error)")
                    XCTAssertEqual(unsettled.type, answer.type, label)
                    XCTAssertEqual(unsettled.httpStatus, status, label)
                    XCTAssertEqual(unsettled.rawCode, answer.code, label)
                    XCTAssertEqual(unsettled.paymentTransId, "trans-open", label)
                    XCTAssertEqual(RedactedCause.simpleName(unsettled.redactedCause.originalType), "ServiceError", label)
                    XCTAssertEqual(transport.sentKeys, ["k-\(label)"], label)
                }
            }
        }
    }

    func testA400WhoseCodeDoesNotLeaveTheOutcomeOpenIsStillAValidationRefusal() async throws {
        let body = #"{"code":"E9001","reason":"Invalid entry point","data":{"paymentTransId":"trans-x"}}"#
        let flow = PayInFixture.makeFlow(transport: RecordingIdempotencyTransport(body: Data(body.utf8), status: 400), key: "k-e9001")

        let error = await PayInFixture.failure(from: { _ = try await flow.capture(PayInFixture.request(cardOnly: true)) })

        XCTAssertNil(error as? PayabliPayInError.Unsettled, "got \(error)")
        let payabli = try XCTUnwrap(error as? any PayabliError)
        XCTAssertEqual(payabli.type, .validation)
        XCTAssertEqual(payabli.rawCode, "E9001")
    }

    // MARK: - Fixtures

    private static let request = PayInFixture.request(cardOnly: true)

    /// Sends one money route through the facade.
    ///
    /// - Parameter route: `capture`, `authorize`, `captureAuthorized` or `void`.
    /// - Parameter transId: the transaction a capture of an authorization or a void names.
    /// - Parameter flow: the facade to send it on.
    private static func send(_ route: String, transId: String, on flow: PayabliPayIn) async throws {
        switch route {
        case "capture":
            _ = try await flow.capture(PayInFixture.request(cardOnly: true))
        case "authorize":
            _ = try await flow.authorize(PayInFixture.request(cardOnly: true))
        case "captureAuthorized":
            _ = try await flow.captureAuthorizedTransaction(
                PayabliPayInAuthorizedRequest(transId: transId, paymentDetails: PayabliPayInPaymentDetails(totalAmount: 10))
            )
        case "void":
            _ = try await flow.voidTransaction(transId)
        default:
            XCTFail("no route named \(route)")
        }
    }

    private static let card = PayabliPayInCardData(
        cardNumber: "4111 1111 1111 1111",
        expiryMonth: 2,
        expiryYear: 2037,
        securityCode: "123",
        holderName: "Test Holder",
        postalCode: "12345"
    )

    private func failure(_ body: () async throws -> Void) async -> any Error {
        do {
            try await body()
        } catch {
            return error
        }
        XCTFail("expected a failure")
        return CancellationError()
    }
}

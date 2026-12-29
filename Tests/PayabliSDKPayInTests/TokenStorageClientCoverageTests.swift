import Foundation
@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

final class TokenStorageClientCoverageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    func testAStoreBadRequestCarriesTheRoutesResponseTextInItsDetail() async throws {
        let transport = CoverageMockTransport(statusCode: 400, responseBody: """
        { "responseText": "Paypoint not found or inactive" }
        """)
        let client = PayInPaymentFlowTokenStorageClient(transport: transport)

        do {
            _ = try await client.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected a validation error")
        } catch let PayabliPaymentError.validation(validation) {
            XCTAssertEqual(validation.detail, "Paypoint not found or inactive")
            XCTAssertTrue(validation.errors.isEmpty, "the route names no field, so none is invented")
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    func testAFailedAddSendsItsQueryAndSurfacesTheTransportError() async throws {
        let transport = CoverageFailingTransport(error: PayabliGenericError(
            type: .networkError,
            reason: "Offline"
        ))
        let client = PayInPaymentFlowTokenStorageClient(transport: transport)

        do {
            _ = try await client.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                )),
                options: PayabliPayInStoreOptions(
                    createAnonymous: false,
                    temporary: true
                )
            )
            XCTFail("Expected transport error")
        } catch let error as PayabliGenericError {
            XCTAssertEqual(error.type, .networkError)
        } catch {
            XCTFail("Wrong error: \(error)")
        }

        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.path, "/api/TokenStorage/add")
        XCTAssertTrue(request.query.contains(URLQueryItem(name: "createAnonymous", value: "false")))
        XCTAssertTrue(request.query.contains(URLQueryItem(name: "temporary", value: "true")))
        XCTAssertFalse(request.headers.keys.contains { $0.lowercased() == "authorization" })
    }

    func testArrayAndNonJSONResponsesAreDecodingErrors() async throws {
        let arrayTransport = CoverageMockTransport(responseBody: """
        [
          {
            "cardNumber": "4111111111111111",
            "billingEmail": "jane@example.com",
            "resultText": "Visible"
          }
        ]
        """)
        let arrayClient = PayInPaymentFlowTokenStorageClient(transport: arrayTransport)

        do {
            _ = try await arrayClient.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected decoding error")
        } catch let error as PayabliPayInError.Undecodable {
            XCTAssertEqual(error.type, .decodingError)
            XCTAssertEqual(error.httpStatus, 200)
        } catch {
            XCTFail("Wrong error: \(error)")
        }

        let nonJSONTransport = CoverageMockTransport(responseBody: "gateway text response")
        let nonJSONClient = PayInPaymentFlowTokenStorageClient(transport: nonJSONTransport)

        do {
            _ = try await nonJSONClient.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected decoding error")
        } catch let error as PayabliPayInError.Undecodable {
            XCTAssertEqual(error.type, .decodingError)
            XCTAssertEqual(error.httpStatus, 200)
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    func testApprovedResultCodeWithoutSuccessFlagDecodesStoredMethod() async throws {
        let transport = CoverageMockTransport(responseBody: """
        {
          "responseText": "Success",
          "responseData": {
            "referenceId": "stored-result-code",
            "resultCode": 1,
            "resultText": "Approved"
          }
        }
        """)
        let client = PayInPaymentFlowTokenStorageClient(
            transport: transport
        )

        let result = try await client.addMethod(
            entryPoint: "entry",
            paymentMethod: .card(PayabliPayInCardData(
                cardNumber: "4111111111111111",
                expiryMonth: 2,
                expiryYear: 2028,
                securityCode: "123",
                holderName: "Jane Doe",
                postalCode: "33139"
            ))
        )

        XCTAssertEqual(result.storedMethodId, "stored-result-code")
    }

    func testA200ThatClaimsNothingIsARefusalRatherThanAStoredMethod() async throws {
        let transport = CoverageMockTransport(responseBody: """
        { "responseText": "Success" }
        """)
        let client = PayInPaymentFlowTokenStorageClient(transport: transport)

        do {
            _ = try await client.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected a refusal")
        } catch let error as PayabliPayInError.Refused {
            XCTAssertEqual(error.type, .paymentDeclined)
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    func testUnapprovedResultCodeWithoutFailureFlagIsRefused() async throws {
        let transport = CoverageMockTransport(responseBody: """
        {
          "responseText": "Gateway response",
          "responseData": {
            "resultCode": 2,
            "resultText": "Processor declined"
          }
        }
        """)
        let client = PayInPaymentFlowTokenStorageClient(
            transport: transport
        )

        do {
            _ = try await client.addMethod(
                entryPoint: "entry",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected save failure")
        } catch let error as PayabliPayInError.Refused {
            XCTAssertEqual(error.failure.reason, "Processor declined")
            XCTAssertNil(error.failure.code)
            XCTAssertEqual(error.reason, "Processor declined")
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    func testAnInvalidEntryPointDoesNotReachTransport() async throws {
        let invalidEntryTransport = CoverageMockTransport(responseBody: "{}")
        let invalidEntryClient = PayInPaymentFlowTokenStorageClient(
            transport: invalidEntryTransport
        )

        do {
            _ = try await invalidEntryClient.addMethod(
                entryPoint: "   ",
                paymentMethod: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                ))
            )
            XCTFail("Expected invalid entrypoint error")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.reason, "Entrypoint is required.")
            XCTAssertEqual(refusal.field, "entryPoint")
            let requests = await invalidEntryTransport.requests
            XCTAssertTrue(requests.isEmpty)
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    /// A blank token is refused, and this surface answers in its own error type.
    ///
    /// The token is checked where it is installed, which is the session's holder, so the refusal
    /// carries the holder's vocabulary rather than this surface's. Driven through the facade's own
    /// transport, because injecting a double replaces the chain and never reads a credential.
    @MainActor
    func testABlankTokenIsRefusedByTheHolder() async throws {
        let component = flowOnSession(token: "")

        do {
            _ = try await component.storeMethod(PayabliPayInStoreRequest(
                instrument: .card(PayabliPayInCardData(
                    cardNumber: "4111111111111111",
                    expiryMonth: 2,
                    expiryYear: 2028,
                    securityCode: "123",
                    holderName: "Jane Doe",
                    postalCode: "33139"
                )),
                options: PayabliPayInStoreOptions()
            ))
            XCTFail("Expected missing token error")
        } catch let error as PayabliGenericError {
            XCTAssertEqual(error.type, .tokenProviderFailed)
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    @MainActor
    func testACHViewModelSendsWEBAsTheSecCode() async throws {
        let transport = CoverageMockTransport(responseBody: """
        {
          "responseText": "Success",
          "isSuccess": true,
          "responseData": {
            "referenceId": "ach-default-hidden-sec",
            "resultCode": 1,
            "resultText": "Approved",
            "methodReferenceId": "ach-default-hidden-sec"
          }
        }
        """)
        let viewModel = PayabliPayInViewModel(
            component: PayabliPayIn(
                entryPoint: "entry-ach-hidden",
                environment: .sandbox,
                transport: transport
            ),
            operation: .storePaymentMethod(),
            configuration: PayabliPayInFormConfiguration(
                allowedMethods: [.bankAccount],
                defaultMethod: .bankAccount
            )
        )
        viewModel.accountHolder = "Jane Business"
        viewModel.routingNumber = "123456780"
        viewModel.accountNumber = "1111111111111"

        _ = try await viewModel.submit()

        let request = try await coverageFirstRequest(from: transport)
        let body = try coverageParseBody(request)
        let paymentMethod = try XCTUnwrap(body["paymentMethod"] as? [String: Any])
        XCTAssertEqual(paymentMethod["achCode"] as? String, "WEB")
    }

    /// A stored method exists to be charged later, so a reported success that names no method is not one.
    func testASuccessWithNoIdentifierIsUndecodableNotAStoredMethod() async throws {
        let bodies = [
            #"{"responseText":"Success","isSuccess":true}"#,
            #"{"responseText":"Success","isSuccess":true,"responseData":{"resultCode":1}}"#,
            #"{"responseText":"Success","isSuccess":true,"responseData":{"referenceId":null,"resultCode":1}}"#,
            #"{"responseText":"Success","isSuccess":true,"responseData":{"referenceId":7,"resultCode":1}}"#,
            #"{"responseText":"Success","responseData":{"resultCode":1}}"#,
            #"{"responseText":"Success","responseData":{"referenceId":null,"resultCode":1}}"#
        ]
        for body in bodies {
            let client = PayInPaymentFlowTokenStorageClient(transport: CoverageMockTransport(responseBody: body))
            do {
                let stored = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())
                XCTFail("\(body) was reported as stored: \(stored.method)")
            } catch let error as PayabliPayInError.Undecodable {
                XCTAssertEqual(error.type, .decodingError, body)
                XCTAssertEqual(error.reason, "The response could not be read.", body)
                XCTAssertEqual(error.httpStatus, 200, body)
            } catch {
                XCTFail("\(body): wrong error \(type(of: error))")
            }
        }
    }

    /// With no `isSuccess`, an outcome that cannot be read says neither stored nor refused.
    func testAnOutcomeThatCannotBeReadIsUndecodableNotARefusal() async {
        let unreadable = [
            #"{"referenceId":7,"resultCode":1}"#,
            #"{"referenceId":"stored-1","resultCode":1,"methodReferenceId":7}"#,
            #"{"referenceId":"stored-1","resultCode":1,"resultText":7}"#,
            #"{"referenceId":"stored-1","resultCode":1,"explanation":{}}"#,
            #"{"referenceId":"stored-1","resultCode":1,"todoAction":[]}"#,
            #"{"resultCode":2,"resultText":7}"#,
            #"{"resultCode":2,"referenceId":7}"#,
            #""stored-1""#, "[]", "7", "true",
            #"{"referenceId":"stored-1","resultCode":"x"}"#,
            #"{"referenceId":"stored-1","resultCode":""}"#,
            #"{"referenceId":"stored-1","resultCode":true}"#,
            #"{"referenceId":"stored-1","resultCode":{}}"#
        ]
        for responseData in unreadable {
            let error = await storeFailure(#"{"responseText":"Success","responseData":\#(responseData)}"#)
            let undecodable = error as? PayabliPayInError.Undecodable
            XCTAssertNotNil(undecodable, "\(responseData): \(error.map { "\(type(of: $0))" } ?? "stored")")
            XCTAssertEqual(undecodable?.reason, "The response could not be read.", responseData)
            XCTAssertEqual(undecodable?.httpStatus, 201, responseData)
        }
    }

    /// An answer that can be read and claims no success is a refusal, and so is one that says it refused.
    func testAReadableAnswerThatClaimsNoSuccessIsStillARefusal() async {
        let bodies = [
            #"{"responseText":"Declined"}"#,
            #"{"responseText":"Declined","responseData":null}"#,
            #"{"responseText":"Declined","responseData":{}}"#,
            #"{"responseText":"Declined","responseData":{"referenceId":"stored-1","resultCode":null}}"#,
            #"{"responseText":"Declined","responseData":{"referenceId":"stored-1","resultCode":2}}"#,
            #"{"responseText":"Declined","isSuccess":false,"responseData":{"referenceId":7,"resultCode":1}}"#,
            #"{"responseText":"Declined","isSuccess":false,"responseData":{"resultCode":"x"}}"#
        ]
        for body in bodies {
            let error = await storeFailure(body)
            XCTAssertTrue(error is PayabliPayInError.Refused, "\(body): \(error.map { "\(type(of: $0))" } ?? "stored")")
        }
    }

    /// `responseText` is a message, so an answer without one is read for what it says of the save.
    func testAnAnswerWithNoMessageIsReadForItsOutcome() async throws {
        for message in ["", #""responseText":null,"#] {
            let refusals = [
                "{\(message)\"isSuccess\":false}",
                "{\(message)\"isSuccess\":false,\"responseData\":{\"referenceId\":\"stored-1\",\"resultCode\":1}}",
                "{\(message)\"responseData\":{\"resultCode\":2}}"
            ]
            for body in refusals {
                let refused = await storeFailure(body) as? PayabliPayInError.Refused
                XCTAssertEqual(refused?.failure.reason, "Unable to save payment method.", body)
            }

            let unnamed = await storeFailure("{\(message)\"isSuccess\":true}") as? PayabliPayInError.Undecodable
            XCTAssertEqual(unnamed?.reason, "The response could not be read.", message)

            for stored in [
                "{\(message)\"isSuccess\":true,\"responseData\":{\"referenceId\":\"stored-1\"}}",
                "{\(message)\"responseData\":{\"referenceId\":\"stored-1\",\"resultCode\":1}}"
            ] {
                let client = PayInPaymentFlowTokenStorageClient(transport: CoverageMockTransport(responseBody: stored))
                let method = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())
                XCTAssertEqual(method.storedMethodId, "stored-1", stored)
            }
        }
    }

    /// An answer that claims no success is a refusal, whether or not it carries a message.
    func testAnAnswerWithNoMessageAndNoOutcomeIsRefused() async {
        let bodies = [
            #"{"IsSuccess":true,"ResponseText":"Success","ResponseData":{"ReferenceId":"stored-1","ResultCode":1}}"#,
            #"{"message":"ok"}"#,
            #"{"responseText":null}"#,
            #"{"responseText":null,"message":"ok"}"#,
            #"{"isSuccess":null,"responseData":null}"#,
            #"{"responseCode":1}"#,
            #"{"responseData":{}}"#,
            #"{"responseData":{"referenceId":"stored-1"}}"#,
            #"{"responseData":{"ReferenceId":"stored-1","ResultCode":1}}"#
        ]
        for body in bodies {
            let refused = await storeFailure(body) as? PayabliPayInError.Refused
            XCTAssertEqual(refused?.failure.reason, "Unable to save payment method.", body)
        }
    }

    func testAStatedSuccessOrRefusalIsAnOutcomeThatWasRead() throws {
        for body in [#"{"isSuccess":true}"#, #"{"isSuccess":false}"#] {
            let answer = try JSONDecoder().decode(PayabliPayInTokenStorageAPIResponse.self, from: Data(body.utf8))
            XCTAssertFalse(answer.isOutcomeUnreadable, body)
        }
    }

    func testARefusalWithNoMessageGivesItsResultText() async {
        let body = #"{"isSuccess":false,"responseData":{"resultText":"Card declined"}}"#

        let refused = await storeFailure(body) as? PayabliPayInError.Refused

        XCTAssertEqual(refused?.failure.reason, "Card declined")
    }

    func testARefusedPayerWithNoMessageGivesItsResultText() async {
        let body = #"{"responseCode":9005,"responseData":{"resultText":"Payer refused"}}"#
        let transport = CoverageMockTransport(statusCode: 400, responseBody: body)

        do {
            _ = try await PayInPaymentFlowTokenStorageClient(transport: transport)
                .addMethod(entryPoint: "entry", paymentMethod: coverageCard())
            XCTFail("Expected a refusal")
        } catch {
            let refused = error as? PayabliPayInError.Refused
            XCTAssertEqual(refused?.failure.reason, "Payer refused")
            XCTAssertEqual(refused?.failure.code, "9005")
        }
    }

    func testAnEmptyAnswerIsARefusal() async {
        let empty = await storeFailure("{}")
        XCTAssertTrue(empty is PayabliPayInError.Refused)
    }

    func testABodyThatIsNoObjectIsUndecodable() async {
        for body in ["", "null", "[]", "Success"] {
            let error = await storeFailure(body)
            XCTAssertTrue(error is PayabliPayInError.Undecodable, body)
        }
    }

    /// A success flag that is not a boolean says neither stored nor refused, whatever else the answer carries.
    func testASuccessFlagOfTheWrongTypeIsUndecodable() async {
        for flag in [#""true""#, "1"] {
            let error = await storeFailure(
                #"{"responseText":"Success","isSuccess":\#(flag),"responseData":{"referenceId":"stored-1","resultCode":1}}"#
            )
            let undecodable = error as? PayabliPayInError.Undecodable
            XCTAssertEqual(undecodable?.reason, "Failed to decode payment method response", flag)
            XCTAssertEqual(undecodable?.httpStatus, 201, flag)
        }
    }

    /// A message that is not text makes the whole answer unreadable, a stated refusal included.
    func testAMessageOfTheWrongTypeIsUndecodable() async {
        let error = await storeFailure(#"{"responseText":7,"isSuccess":false}"#)
        let undecodable = error as? PayabliPayInError.Undecodable
        XCTAssertEqual(undecodable?.reason, "Failed to decode payment method response")
        XCTAssertEqual(undecodable?.httpStatus, 201)
    }

    func testAResultCodeSentAsTextIsRead() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: CoverageMockTransport(responseBody: """
        {"responseText":"Success","responseData":{"referenceId":"stored-1","resultCode":"1"}}
        """))

        let stored = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())

        XCTAssertEqual(stored.storedMethodId, "stored-1")
    }

    /// - Parameter body: the store's answer, sent with a 201.
    /// - Returns: what the store threw, or nil when it reported a stored method.
    private func storeFailure(_ body: String) async -> (any Error)? {
        let transport = CoverageMockTransport(statusCode: 201, responseBody: body)
        do {
            _ = try await PayInPaymentFlowTokenStorageClient(transport: transport)
                .addMethod(entryPoint: "entry", paymentMethod: coverageCard())
            return nil
        } catch {
            return error
        }
    }

    /// An identifier of only spaces, tabs or line breaks charges nothing, so it is no identifier.
    func testABlankIdentifierIsNoIdentifier() async throws {
        for blank in ["", "  ", #"\n\t"#] {
            let body = #"{"responseText":"Success","isSuccess":true,"responseData":{"referenceId":"\#(blank)","resultCode":1}}"#
            let transport = CoverageMockTransport(statusCode: 201, responseBody: body)
            let client = PayInPaymentFlowTokenStorageClient(transport: transport)
            do {
                _ = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())
                XCTFail("\(body) was reported as stored")
            } catch let error as PayabliPayInError.Undecodable {
                XCTAssertEqual(error.reason, "The response could not be read.", body)
                XCTAssertEqual(error.httpStatus, 201, body)
            } catch {
                XCTFail("\(body): wrong error \(type(of: error))")
            }
        }
    }

    func testAStoredIdentifierIsTrimmed() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: CoverageMockTransport(responseBody: """
        {"responseText":"Success","isSuccess":true,"responseData":{"referenceId":" stored-1\\n\\t","resultCode":1}}
        """))

        let stored = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())

        XCTAssertEqual(stored.storedMethodId, "stored-1")
    }

    /// An explicit refusal wins over a result code of one, so nothing is reported stored against the service's word.
    func testAnExplicitRefusalWinsOverAResultCodeOfOne() async throws {
        let client = PayInPaymentFlowTokenStorageClient(transport: CoverageMockTransport(responseBody: """
        {"responseText":"Declined","isSuccess":false,"responseData":{"referenceId":"stored-1","resultCode":1}}
        """))

        do {
            _ = try await client.addMethod(entryPoint: "entry", paymentMethod: coverageCard())
            XCTFail("Expected a refusal")
        } catch let error as PayabliPayInError.Refused {
            XCTAssertEqual(error.type, .paymentDeclined)
        } catch {
            XCTFail("Wrong error: \(type(of: error))")
        }
    }
}

private func coverageCard() -> PayabliPayInMethodInput {
    .card(PayabliPayInCardData(
        cardNumber: "4111111111111111",
        expiryMonth: 2,
        expiryYear: 2028,
        securityCode: "123",
        holderName: "Jane Doe",
        postalCode: "33139"
    ))
}

private func coverageParseBody(_ request: PayabliRequest) throws -> [String: Any] {
    let body = try XCTUnwrap(request.body)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private func coverageFirstRequest(from transport: CoverageMockTransport) async throws -> PayabliRequest {
    let requests = await transport.requests
    return try XCTUnwrap(requests.first)
}

private actor CoverageMockTransport: PayabliTransport {
    private let statusCode: Int
    private let responseBody: String
    private(set) var requests: [PayabliRequest] = []

    init(statusCode: Int = 200, responseBody: String) {
        self.statusCode = statusCode
        self.responseBody = responseBody
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        requests.append(request)
        return PayabliResponse(
            statusCode: statusCode,
            headers: [:],
            body: Data(responseBody.utf8)
        )
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        throw PayabliGenericError(type: .unknown, reason: "performV2 is not used")
    }
}

private actor CoverageFailingTransport: PayabliTransport {
    private let error: Error
    private(set) var requests: [PayabliRequest] = []

    init(error: Error) {
        self.error = error
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        requests.append(request)
        throw error
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        throw PayabliGenericError(type: .unknown, reason: "performV2 is not used")
    }
}

@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A card's postal code is a US ZIP: exactly five ASCII digits once trimmed. Anything else is refused before
/// anything is sent, on every path a card is sent through.
@MainActor
final class PayInPostalCodeRuleTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    // MARK: - The rule

    func testAFiveDigitZipIsAcceptedAndSentTrimmed() throws {
        for postalCode in ["12345", "00501", " 12345 ", "\t12345\n", "\u{00A0}12345"] {
            let card = Self.card(postalCode: postalCode)

            XCTAssertNoThrow(try card.validate(.default), "\(postalCode.debugDescription) was refused")
            let fragment = try PayInBodyWriter.storeFragment(.card(card))
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(fragment.rawCopy())) as? [String: Any]
            )
            XCTAssertEqual(object["cardzip"] as? String, postalCode == "00501" ? "00501" : "12345", postalCode.debugDescription)
        }
    }

    func testAnythingButFiveAsciiDigitsIsRefusedAtTheCardsPostalCode() {
        let refused = [
            "1234", "123456", "123456789", "12345-6789", "12-45", "1234-", "12 45", "12\t45", "123\n45",
            "+1234", "-1234", "12.34", "1234a", "K1A0B", "ABCDE", "AAAAAAAAAAAAA", "１２３４５", "٠١٢٣٤",
            "1234" + "5\u{0301}", "1234" + "5\u{FE0F}\u{20E3}"
        ]
        for postalCode in refused {
            XCTAssertThrowsError(try Self.card(postalCode: postalCode).validate(.default), postalCode.debugDescription) { error in
                let refusal = error as? PayabliPayInError.InvalidInput
                XCTAssertEqual(refusal?.field, "paymentMethod.cardzip", postalCode.debugDescription)
                XCTAssertEqual(refusal?.reason, "Card Postal Code must be 5 digits.", postalCode.debugDescription)
                XCTAssertEqual(refusal?.type, .validation, postalCode.debugDescription)
                XCTAssertEqual(refusal?.code, 1016, postalCode.debugDescription)
                XCTAssertEqual(refusal?.type.rawValue, "VALIDATION_ERROR", postalCode.debugDescription)
            }
        }
    }

    func testABlankPostalCodeIsStillRefusedAsMissing() {
        for postalCode in ["", "   "] {
            XCTAssertThrowsError(try Self.card(postalCode: postalCode).validate(.default)) { error in
                let refusal = error as? PayabliPayInError.InvalidInput
                XCTAssertEqual(refusal?.field, "paymentMethod.cardzip")
                XCTAssertEqual(refusal?.reason, "Card Postal Code is required.")
            }
        }
    }

    func testTheZipPredicateTakesExactlyFiveAsciiDigits() {
        XCTAssertTrue("12345".payabliIsUSZip)
        XCTAssertTrue("00000".payabliIsUSZip)
        for value in ["", "1234", "123456", " 12345", "12-45", "１２３４５", "1234" + "5\u{0301}"] {
            XCTAssertFalse(value.payabliIsUSZip, value.debugDescription)
        }
    }

    // MARK: - Every path a card is sent through

    func testCaptureSendsAZipAndSendsNothingForAnythingElse() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).capture(Self.payment(postalCode: " 12345 "))
        try await Self.assertSentOnce(sent, cardzip: "12345")

        let refused = RawCountTransport()
        await Self.assertRefused { _ = try await self.flow(refused).capture(Self.payment(postalCode: "12345-6789")) }
        let count = await refused.count
        XCTAssertEqual(count, 0, "a refused postal code reached the transport")
    }

    func testAuthorizeSendsAZipAndSendsNothingForAnythingElse() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).authorize(Self.payment(postalCode: "12345"))
        try await Self.assertSentOnce(sent, cardzip: "12345")

        let refused = RawCountTransport()
        await Self.assertRefused { _ = try await self.flow(refused).authorize(Self.payment(postalCode: "12345-6789")) }
        let count = await refused.count
        XCTAssertEqual(count, 0, "a refused postal code reached the transport")
    }

    func testStoreMethodSendsAZipAndSendsNothingForAnythingElse() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).storeMethod(PayabliPayInStoreRequest(
            instrument: .card(Self.card(postalCode: "12345")),
            options: PayabliPayInStoreOptions()
        ))
        try await Self.assertSentOnce(sent, cardzip: "12345")

        let refused = RawCountTransport()
        await Self.assertRefused {
            _ = try await self.flow(refused).storeMethod(PayabliPayInStoreRequest(
                instrument: .card(Self.card(postalCode: "12345-6789")),
                options: PayabliPayInStoreOptions()
            ))
        }
        let count = await refused.count
        XCTAssertEqual(count, 0, "a refused postal code reached the transport")
    }

    // MARK: - The Objective-C requests

    func testAnObjectiveCCardPaymentWithAZipPlusFourIsRefusedUnsent() async {
        let transport = RecordingIdempotencyTransport(body: PayInFixture.approved)
        let bridge = PayabliPayInObjC(component: PayInFixture.makeFlow(transport: transport, key: "k1"))
        let request = PayabliPayInRequestObjC.card(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2037,
            securityCode: "123",
            holderName: "Jane Doe",
            postalCode: "12345-6789",
            saveIfSuccess: false,
            totalAmount: 10
        )

        let error: NSError? = await withCheckedContinuation { continuation in
            bridge.capture(request) { _, error in continuation.resume(returning: error) }
        }

        Self.assertRefusedAtTheCardZip(error)
        XCTAssertEqual(transport.count, 0, "a refused postal code reached the transport")
    }

    func testAnObjectiveCCardAuthorizationWithAZipPlusFourIsRefusedUnsent() async {
        let transport = RecordingIdempotencyTransport(body: PayInFixture.approved)
        let bridge = PayabliPayInObjC(component: PayInFixture.makeFlow(transport: transport, key: "k1"))
        let request = PayabliPayInRequestObjC.card(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2037,
            securityCode: "123",
            holderName: "Jane Doe",
            postalCode: "12345-6789",
            saveIfSuccess: false,
            totalAmount: 10
        )

        let error: NSError? = await withCheckedContinuation { continuation in
            bridge.authorize(request) { _, error in continuation.resume(returning: error) }
        }

        Self.assertRefusedAtTheCardZip(error)
        XCTAssertEqual(error?.code, 1016)
        XCTAssertEqual(transport.count, 0, "a refused postal code reached the transport")
    }

    func testAnObjectiveCCardStoreWithAZipPlusFourIsRefusedUnsent() async {
        let transport = RecordingIdempotencyTransport(body: PayInFixture.approved)
        let bridge = PayabliPayInObjC(component: PayInFixture.makeFlow(transport: transport, key: "k1"))
        let request = PayabliPayInStoreRequestObjC.card(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2037,
            securityCode: "123",
            holderName: "Jane Doe",
            postalCode: "12345-6789"
        )

        let error: NSError? = await withCheckedContinuation { continuation in
            bridge.storeMethod(request) { _, error in continuation.resume(returning: error) }
        }

        Self.assertRefusedAtTheCardZip(error)
        XCTAssertEqual(transport.count, 0, "a refused postal code reached the transport")
    }

    // MARK: - The host's own billing postal code

    func testCaptureSendsTheHostsBillingZipAsGiven() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).capture(Self.payment(postalCode: "12345", hostBillingZip: "host-33139"))
        try await Self.assertSentOnce(sent, cardzip: "12345", billingZip: "host-33139")
    }

    func testAuthorizeSendsTheHostsBillingZipAsGiven() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).authorize(Self.payment(postalCode: "12345", hostBillingZip: "host-33139"))
        try await Self.assertSentOnce(sent, cardzip: "12345", billingZip: "host-33139")
    }

    /// The store body writes the host's customer fields as given, so the edge whitespace reaches the wire too.
    func testStoreMethodSendsTheHostsBillingZipAsGiven() async throws {
        let sent = RawCountTransport()
        _ = try await flow(sent).storeMethod(PayabliPayInStoreRequest(
            instrument: .card(Self.card(postalCode: "12345")),
            options: PayabliPayInStoreOptions(customerData: PayabliPayInCustomerData(billingZip: " host-33139 "))
        ))
        try await Self.assertSentOnce(sent, cardzip: "12345", billingZip: " host-33139 ")
    }

    // MARK: - Support

    private func flow(_ transport: RawCountTransport) -> PayabliPayIn {
        PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)
    }

    private static func card(postalCode: String) -> PayabliPayInCardData {
        PayabliPayInCardData(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2037,
            securityCode: "123",
            holderName: "Jane Doe",
            postalCode: postalCode
        )
    }

    private static func payment(postalCode: String, hostBillingZip: String? = nil) -> PayabliPayInRequest {
        PayabliPayInRequest(
            paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: card(postalCode: postalCode))),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 10),
                customerData: hostBillingZip.map { PayabliPayInCustomerData(billingZip: $0) }
            )
        )
    }

    private static func assertSentOnce(
        _ transport: RawCountTransport,
        cardzip: String,
        billingZip: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1, file: file, line: line)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(requests.first?.body)) as? [String: Any],
            file: file,
            line: line
        )
        let paymentMethod = try XCTUnwrap(body["paymentMethod"] as? [String: Any], file: file, line: line)
        XCTAssertEqual(paymentMethod["cardzip"] as? String, cardzip, file: file, line: line)
        if let billingZip {
            let customer = try XCTUnwrap(body["customerData"] as? [String: Any], file: file, line: line)
            XCTAssertEqual(customer["billingZip"] as? String, billingZip, file: file, line: line)
        }
    }

    private static func assertRefusedAtTheCardZip(
        _ error: NSError?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(error?.code, PayabliErrorType.validation.number, file: file, line: line)
        XCTAssertEqual(error?.userInfo["field"] as? String, "paymentMethod.cardzip", file: file, line: line)
        XCTAssertEqual(error?.localizedDescription, "Card Postal Code must be 5 digits.", file: file, line: line)
    }

    private static func assertRefused(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ send: () async throws -> Void
    ) async {
        do {
            try await send()
            XCTFail("a postal code that is not a ZIP was sent", file: file, line: line)
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.field, "paymentMethod.cardzip", file: file, line: line)
            XCTAssertEqual(refusal.reason, "Card Postal Code must be 5 digits.", file: file, line: line)
        } catch {
            XCTFail("Wrong error: \(error)", file: file, line: line)
        }
    }
}

/// Counts every request as it arrives, before anything is decoded, so a request the client began counts as sent.
private actor RawCountTransport: PayabliTransport {
    private(set) var requests: [PayabliRequest] = []

    var count: Int {
        requests.count
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        PayabliSendMark.current?.set()
        requests.append(request)
        return PayabliResponse(statusCode: 201, headers: [:], body: Data(Self.body(for: request).utf8))
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        PayabliSendMark.current?.set()
        requests.append(request)
        return try JSONDecoder().decode(PayabliV2Envelope<T>.self, from: Data(Self.body(for: request).utf8))
    }

    private static func body(for request: PayabliRequest) -> String {
        if request.path.hasSuffix("/authorize") {
            return authorizedResponse
        }
        return request.path.hasSuffix("/getpaid") ? approvedResponse : storedMethodResponse
    }

    private static let storedMethodResponse = """
    {
      "responseText": "Success",
      "isSuccess": true,
      "responseData": {
        "referenceId": "stored-123",
        "resultCode": 1,
        "resultText": "Approved",
        "customerId": 4440,
        "methodReferenceId": "stored-123"
      }
    }
    """

    private static let approvedResponse = """
    {
      "code": "A0000",
      "reason": "Approved",
      "data": {
        "paymentTransId": "3040-transaction",
        "method": "card",
        "transStatus": 1,
        "operation": "Sale",
        "responseData": {
          "resultCode": "A0000",
          "resultCodeText": "Approved"
        }
      },
      "token": null
    }
    """

    private static let authorizedResponse = """
    {
      "code": "A0002",
      "reason": "Authorized",
      "data": {
        "paymentTransId": "3040-auth",
        "method": "card",
        "transStatus": 11,
        "operation": "Auth",
        "responseData": {
          "resultCode": "A0002",
          "resultCodeText": "Authorized"
        }
      },
      "token": null
    }
    """
}

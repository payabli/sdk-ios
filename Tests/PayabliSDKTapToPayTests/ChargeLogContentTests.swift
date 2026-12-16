import Foundation
@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

/// The order description and invoice number are the merchant's own text. The facade's and the reader's charge records
/// name the amount, the currency and Payabli's transaction id, and neither. Each case anchors on the record it expects.
@available(iOS 18.0, *)
@MainActor
final class ChargeLogContentTests: XCTestCase {
    private static let orderDescription = "SENTINEL-ORDER-QZXW"
    private static let invoiceNumber = "SENTINEL-INVOICE-QJVK"
    private static let merchantOrderId = "SENTINEL-ORDERID-QPLM"
    private static let firstName = "SENTINEL-NAME-QRTY"
    /// A real id's form whose hex part holds a 16-digit run, as about 1 charge in 29 does.
    private static let paymentTransId = "123-4111111111111111aaaaaaaaaaaaaaaa"

    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    func testTheFacadesChargeRecordsCarryItsAmountAndNoneOfTheMerchantsText() async throws {
        let sink = LogLineSink()
        let ttp = try await makeReadyTTP(logging: sink)

        _ = try await ttp.charge(
            paymentDetails: PayabliTTPPaymentDetails(amount: 12.5, currency: .usd),
            customer: PayabliTTPCustomerData(firstName: Self.firstName),
            invoice: PayabliTTPInvoiceData(invoiceNumber: Self.invoiceNumber),
            orderDescription: Self.orderDescription
        )

        assertLineLogged("[charge] → amount=12.5 serviceFee=0 currency=USD", in: sink)
        assertLineLogged("[charge] customer firstName=[REDACTED]", in: sink)
        assertNoneLogged([Self.orderDescription, Self.invoiceNumber, Self.firstName], in: sink)
    }

    func testTheReadersChargeLineNamesTheTransactionAndNoneOfTheMerchantsText() {
        let request = CardReadRequest(
            amount: 12.5,
            merchantTransactionId: Self.paymentTransId,
            merchantOrderId: Self.merchantOrderId,
            merchantInvoiceNumber: Self.invoiceNumber
        )

        let line = FiservCardReader.chargeLine(for: request, currency: "USD").rendered

        XCTAssertEqual(line, "[fiserv.charges] → amount=12.5 currency=USD merchantTxId=123-4111111111111111aaaaaaaaaaaaaaaa")
        for value in [Self.merchantOrderId, Self.invoiceNumber] {
            XCTAssertFalse(line.contains(value), "\(value) reached the reader's charge line")
        }
    }

    /// `Decimal(19.99)` is built from a binary `Double` and holds `19.989999999999997952`. The charge record writes the
    /// amount as it is charged, at two places.
    func testAHostsBinaryAmountIsLoggedAsItIsCharged() async throws {
        let sink = LogLineSink()
        let ttp = try await makeReadyTTP(logging: sink)

        _ = try await ttp.charge(paymentDetails: PayabliTTPPaymentDetails(amount: Decimal(19.99), currency: .usd))

        assertLineLogged("[charge] → amount=19.99 serviceFee=0 currency=USD", in: sink)
        XCTAssertFalse(sink.lines.contains { $0.contains("[REDACTED]") }, "\(sink.lines)")
    }

    func testTheReadersChargeLineBeforeTheReaderIsConfiguredNamesNoCurrency() {
        let request = CardReadRequest(
            amount: Decimal(19.99),
            merchantTransactionId: Self.paymentTransId,
            merchantOrderId: nil,
            merchantInvoiceNumber: nil
        )

        let line = FiservCardReader.chargeLine(for: request, currency: nil).rendered

        XCTAssertEqual(line, "[fiserv.charges] → amount=19.99 currency=<nil> merchantTxId=TXN-LOG-CONTENT")
    }

    // MARK: - Fixture

    private func makeReadyTTP(logging sink: LogLineSink) async throws -> PayabliTTP {
        StubURLProtocol.handler = Self.stubHandler
        let provider = MockTapToPayProvider()
        provider.readingResult = .success(CardReadResult(provider: "mock", encryptedPayload: Data(), outcome: .approved))
        let ttp = PayabliTTP(
            config: try PayabliConfig(entryPoint: "e", environment: .sandbox, tokenProvider: { "seed_token" }),
            provider: provider,
            attestation: MockDeviceAttestationService(),
            retryPolicy: RetryPolicy(maxAttempts: 1, baseDelay: 0, maxDelay: 0, multiplier: 1, maxJitter: 0),
            session: StubURLProtocol.makeSession(),
            logger: sink.logger
        )
        try await ttp.initialize()
        XCTAssertEqual(ttp.sessionState, .ready, "the fixture itself is broken if this fails")
        return ttp
    }

    private static let stubHandler: StubURLProtocol.Handler = { request in
        let path = request.url?.path ?? ""
        let body: [String: Any] = if path.contains("/MoneyIn/") {
            ["code": "A01", "data": ["paymentTransId": ChargeLogContentTests.paymentTransId]]
        } else {
            [
                "responseCode": 1,
                "isSuccess": true,
                "responseData": [
                    "credentials": ["secretKey": "s", "apiKey": "a", "merchantId": "m", "terminalId": "t"]
                ]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, data)
    }
}

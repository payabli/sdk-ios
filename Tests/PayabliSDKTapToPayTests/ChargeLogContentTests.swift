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
    private static let paymentTransId = "3040-3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"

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

    func testTheChargeHandsTheReaderTheIdAsReadFromTheInitiateAnswer() async throws {
        let provider = MockTapToPayProvider()
        let ttp = try await makeReadyTTP(logging: LogLineSink(), provider: provider)
        let answer = try JSONSerialization.data(withJSONObject: ["paymentTransId": Self.paymentTransId])

        _ = try await ttp.charge(paymentDetails: PayabliTTPPaymentDetails(amount: 1, currency: .usd))

        let request = try XCTUnwrap(provider.lastReadRequest)
        XCTAssertEqual(request.merchantTransactionId, Self.paymentTransId)
        XCTAssertEqual(request.loggedTransactionId, try JSONDecoder().decode(InitiateData.self, from: answer).loggedTransId)
    }

    func testTheReadersChargeLineNamesTheTransactionAndNoneOfTheMerchantsText() throws {
        let answer = try JSONSerialization.data(withJSONObject: ["paymentTransId": Self.paymentTransId])
        let request = CardReadRequest(
            amount: 12.5,
            merchantTransactionId: Self.paymentTransId,
            loggedTransactionId: try JSONDecoder().decode(InitiateData.self, from: answer).loggedTransId,
            merchantOrderId: Self.merchantOrderId,
            merchantInvoiceNumber: Self.invoiceNumber
        )

        let line = FiservCardReader.chargeLine(for: request, currency: .usd).rendered

        XCTAssertEqual(line, "[fiserv.charges] → amount=12.5 currency=USD paypoint=3040 txn=3a7f21c9e0b84d5f9a6e2c1b7d0f4e38")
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

    /// The opening request sends the fee unrounded, so the charge record writes it as sent: 0.499, never 0.5.
    func testTheServiceFeeIsLoggedAsTheOpeningRequestSendsIt() async throws {
        let sink = LogLineSink()
        let ttp = try await makeReadyTTP(logging: sink)
        let opening = SentBodies()
        StubURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/MoneyIn/initiate") == true {
                opening.keep(request.payabliTestBody)
            }
            return try Self.stubHandler(request)
        }

        _ = try await ttp.charge(paymentDetails: PayabliTTPPaymentDetails(
            amount: 12.5,
            serviceFee: try XCTUnwrap(Decimal(string: "0.499")),
            currency: .usd
        ))

        let body = try XCTUnwrap(String(bytes: XCTUnwrap(opening.first), encoding: .utf8))
        let field = try XCTUnwrap(body.range(of: #""serviceFee":[^,}]+"#, options: .regularExpression), body)
        let sent = body[field].dropFirst(#""serviceFee":"#.count)
        XCTAssertEqual(sent, "0.499")
        assertLineLogged("[charge] → amount=12.5 serviceFee=\(sent) currency=USD", in: sink)
    }

    /// A fee written as a float literal holds binary digits past its own (0.499 is 0.4990000000000001024), so the record
    /// writes it at six places, and the digit check does not redact it.
    func testAServiceFeeWrittenAsAFloatLiteralIsLoggedAtSixPlaces() async throws {
        let sink = LogLineSink()
        let ttp = try await makeReadyTTP(logging: sink)

        _ = try await ttp.charge(paymentDetails: PayabliTTPPaymentDetails(amount: 12.5, serviceFee: 0.499, currency: .usd))

        assertLineLogged("[charge] → amount=12.5 serviceFee=0.499 currency=USD", in: sink)
    }

    /// Other fees a `Double` cannot hold exactly, each written as its own digits once rounded for the record.
    func testFeesMadeFromADoubleAreWrittenAsTheirOwnDigits() {
        for (fee, written) in [(Decimal(0.07), "0.07"), (Decimal(0.57), "0.57"), (Decimal(3.133), "3.133")] {
            let record: PayabliLogMessage = "serviceFee=\(fee.roundedForRecord)"
            XCTAssertEqual(record.rendered, "serviceFee=\(written)")
        }
    }

    func testTheReadersChargeLineBeforeTheReaderIsConfiguredNamesNoCurrency() {
        let request = CardReadRequest(
            amount: Decimal(19.99),
            merchantTransactionId: Self.paymentTransId,
            loggedTransactionId: nil,
            merchantOrderId: nil,
            merchantInvoiceNumber: nil
        )

        let line = FiservCardReader.chargeLine(for: request, currency: nil).rendered

        XCTAssertEqual(line, "[fiserv.charges] → amount=19.99 currency=<nil> txn=<nil>")
    }

    // MARK: - Fixture

    /// The bodies of the requests a test's handler kept, read on the loader's thread and asserted on the test's.
    private final class SentBodies: @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [Data] = []

        var first: Data? {
            lock.withLock { bodies.first }
        }

        /// - Parameter body: a request's body, or nil when it had none.
        func keep(_ body: Data?) {
            lock.withLock { bodies.append(body ?? Data()) }
        }
    }

    private func makeReadyTTP(
        logging sink: LogLineSink,
        provider: MockTapToPayProvider = MockTapToPayProvider()
    ) async throws -> PayabliTTP {
        StubURLProtocol.handler = Self.stubHandler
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

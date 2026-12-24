@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

@MainActor
final class PaymentFormRefusalTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    func testAnAmountRefusalSendsNothingAndKeepsTheCardFields() async throws {
        let transport = RecordingTransport()
        let viewModel = form(
            on: transport,
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 0, currency: .usd),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("a total of zero is refused")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.reason, "Total amount must be greater than 0.")
            XCTAssertEqual(refusal.field, "paymentDetails.totalAmount")
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
        XCTAssertNotNil(viewModel.failureMessage)
        XCTAssertEqual(viewModel.cardNumber.filter(\.isNumber), "4111111111111111")
        XCTAssertEqual(viewModel.cardExpiration, "02/37")
        XCTAssertEqual(viewModel.cardCvv, "999")
    }

    func testAFormRetryNamingNoReferenceSendsNothing() async throws {
        let transport = RecordingTransport()
        let viewModel = form(
            on: transport,
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34, currency: .usd),
            attempt: .retry,
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("a retry naming no payment is refused")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.reason, "A retry must name the paymentReference of the payment it repeats.")
            XCTAssertEqual(refusal.field, "paymentReference")
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testAnAmountRefusalKeepsTheBankFields() async throws {
        let viewModel = form(
            on: RecordingTransport(),
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 0.30, surchargeFee: -0.50, currency: .usd),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.bankAccount], defaultMethod: .bankAccount)
        )
        viewModel.accountHolder = "Jane Business"
        viewModel.routingNumber = "123456780"
        viewModel.accountNumber = "1111111111"

        do {
            _ = try await viewModel.submit()
            XCTFail("a negative surcharge is refused")
        } catch is PayabliPayInError.InvalidInput {}
        XCTAssertEqual(viewModel.routingNumber, "123456780")
        XCTAssertEqual(viewModel.accountNumber, "1111111111")
    }

    func testARefusalInTheFlowBeforeSendingKeepsTheCardFields() async throws {
        let transport = RecordingTransport()
        let viewModel = form(
            on: transport,
            entryPoint: "  ",
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34, currency: .usd),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("a blank entry point is refused")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.reason, "Entrypoint is required.")
            XCTAssertEqual(refusal.field, "entryPoint")
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(viewModel.cardNumber.filter(\.isNumber), "4111111111111111")
        XCTAssertEqual(viewModel.cardCvv, "999")
    }

    func testFeesThatReachTheTotalAreSentAsSuppliedAndStillDrawTheirRows() async throws {
        let transport = RecordingTransport()
        let paymentDetails = PayabliPayInPaymentDetails(
            totalAmount: 1.00,
            serviceFee: 0.60,
            surchargeFee: 0.40,
            currency: .usd
        )
        let configuration = PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        let viewModel = form(on: transport, paymentDetails: paymentDetails, configuration: configuration)
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("the send fails")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTFail("refused on the device: \(refusal.reason)")
        } catch {}
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.first?.body)) as? [String: Any])
        let sent = try XCTUnwrap(body["paymentDetails"] as? [String: Any])
        XCTAssertEqual((sent["totalAmount"] as? NSNumber)?.decimalValue, Decimal(string: "1"))
        XCTAssertEqual((sent["serviceFee"] as? NSNumber)?.decimalValue, Decimal(string: "0.6"))
        XCTAssertEqual((sent["surchargeFee"] as? NSNumber)?.decimalValue, Decimal(string: "0.4"))

        let summary = PayInSummaryPlacement.place(configuration.cardSections, paymentDetails: paymentDetails).last
        XCTAssertEqual(summary?.rows.map(\.field), [.serviceFee, .surchargeFee])
        XCTAssertEqual(summary?.total, Decimal(string: "1"))
    }

    func testAFailureAfterSendingClearsTheCardFields() async throws {
        let transport = RecordingTransport()
        let viewModel = form(
            on: transport,
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34, currency: .usd),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("the send fails")
        } catch {}
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(viewModel.cardNumber, "")
        XCTAssertEqual(viewModel.cardExpiration, "")
        XCTAssertEqual(viewModel.cardCvv, "")
    }

    func testAPaymentRefusedWith401OnItsReplayTooKeepsTheCardFields() async throws {
        let http = UnauthorizedTransport()
        let tokens = TokenSequence()
        let config = try PayabliConfig(entryPoint: "entry", environment: .sandbox, tokenProvider: { await tokens.next() })
        let auth = PayabliAuth(config: config, telemetrySession: .of(config))
        let transport = AuthenticatedTransport(base: http, auth: auth, logger: PayabliLogger(category: .network))
        let viewModel = PayabliPayInViewModel(
            component: PayabliPayIn(
                entryPoint: "entry",
                environment: .sandbox,
                transport: transport
            ),
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34, currency: .usd)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("both sends are refused with 401")
        } catch {}
        let sends = await http.count
        XCTAssertEqual(sends, 2, "the payment and its replay")
        XCTAssertEqual(viewModel.cardNumber.filter(\.isNumber), "4111111111111111")
        XCTAssertEqual(viewModel.cardCvv, "999")
    }

    func testAMissingRequiredFieldIsRefusedBeforeAnythingIsSent() async throws {
        let transport = RecordingTransport()
        let viewModel = form(
            on: transport,
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34, currency: .usd),
            configuration: PayabliPayInFormConfiguration(
                allowedMethods: [.card],
                defaultMethod: .card,
                requiredFields: [.firstName]
            )
        )
        fillCard(viewModel)

        do {
            _ = try await viewModel.submit()
            XCTFail("a missing first name is refused")
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.reason, "First name is required.")
            XCTAssertEqual(refusal.field, "customerData.firstName")
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(viewModel.cardNumber.filter(\.isNumber), "4111111111111111")
        XCTAssertEqual(viewModel.cardCvv, "999")
    }

    private func form(
        on transport: RecordingTransport,
        entryPoint: String = "entry",
        paymentDetails: PayabliPayInPaymentDetails,
        attempt: PayabliAttempt = .newPayment,
        configuration: PayabliPayInFormConfiguration
    ) -> PayabliPayInViewModel {
        PayabliPayInViewModel(
            component: PayabliPayIn(
                entryPoint: entryPoint,
                environment: .sandbox,
                transport: transport
            ),
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: paymentDetails, attempt: attempt)),
            configuration: configuration
        )
    }

    private func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = "Jane Doe"
        viewModel.cardNumber = "4111111111111111"
        viewModel.cardExpiration = "02/37"
        viewModel.cardCvv = "999"
        viewModel.cardZip = "12345"
    }
}

/// Answers every request 401 after the hand-off, as the service does for a credential it refuses.
private actor UnauthorizedTransport: PayabliTransport {
    private(set) var count = 0

    func perform(_: PayabliRequest) async throws -> PayabliResponse {
        // It stands for the service, so every call has reached the HTTP layer.
        PayabliSendMark.current?.set()
        count += 1
        return PayabliResponse(statusCode: 401, headers: [:], body: Data())
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        _ = try await perform(request)
        throw PayabliGenericError(type: .tokenExpired, reason: "not answered in this test")
    }
}

/// A new token on every call, so a refresh never returns the token just refused.
private actor TokenSequence {
    private var issued = 0

    func next() -> String {
        issued += 1
        return "token-\(issued)"
    }
}

/// Records every request and fails it after the hand-off, so a request that reaches it counts as sent.
private actor RecordingTransport: PayabliTransport {
    private(set) var requests: [PayabliRequest] = []

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        // It stands for the service, so every call has reached the HTTP layer.
        PayabliSendMark.current?.set()
        requests.append(request)
        throw PayabliGenericError(type: .networkError, reason: "not answered in this test")
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        _ = try await perform(request)
        throw PayabliGenericError(type: .networkError, reason: "not answered in this test")
    }
}

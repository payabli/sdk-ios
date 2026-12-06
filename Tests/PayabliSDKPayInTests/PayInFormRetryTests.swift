@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A form whose payment's outcome is unknown, handed the same payment again as a retry.
@MainActor
final class PayInFormRetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let transport = ScriptedTransport()
    private lazy var flow = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)

    func testAFormHandedTheSamePaymentAsARetryResendsTheKeyItHeld() async throws {
        transport.script = [.lost, .approved]
        let configuration = PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        let viewModel = PayabliPayInViewModel(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                paymentReference: "p1"
            )),
            configuration: configuration
        )
        fillCard(viewModel)
        _ = await PayInFixture.failure { _ = try await viewModel.submit() }

        viewModel.update(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                paymentReference: "p1",
                attempt: .retry
            )),
            configuration: configuration,
            labels: PayabliPayInFormLabels()
        )
        fillCard(viewModel)
        _ = try await viewModel.submit()

        XCTAssertEqual(transport.sentKeys.count, 2)
        XCTAssertEqual(transport.sentKeys.first, transport.sentKeys.last, "the retry did not resend the held key")
    }

    func testAnUpdateToAnEmptyPaymentReferenceIsTheOperationSubmitted() async {
        transport.script = [.approved]
        let configuration = PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        let payment = PayabliPayInPaymentDetails(totalAmount: 12.34)
        let viewModel = PayabliPayInViewModel(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: payment)),
            configuration: configuration
        )
        viewModel.update(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: payment, paymentReference: "")),
            configuration: configuration,
            labels: PayabliPayInFormLabels()
        )
        fillCard(viewModel)

        let error = await PayInFixture.failure { _ = try await viewModel.submit() }

        guard error is PayabliPayInError.InvalidInput else { return XCTFail("Wrong error: \(String(describing: error))") }
        XCTAssertTrue(transport.sentKeys.isEmpty, "the blank reference was refused before sending")
    }

    func testATapSubmitsTheOperationTheFormHoldsNow() async throws {
        transport.script = [.approved]
        let configuration = PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        let payment = PayabliPayInPaymentDetails(totalAmount: 12.34)
        let viewModel = PayabliPayInViewModel(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: payment)),
            configuration: configuration
        )
        viewModel.appeared()
        fillCard(viewModel)
        var failures: [any PayabliError] = []
        var completions = 0
        let form = PayabliPayInForm(
            viewModel: viewModel,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: payment, paymentReference: "")),
            onCompleted: { _ in completions += 1 },
            onFailed: { failures.append($0) },
            onMethodChanged: { _ in }
        )

        form.submitForOutcome()
        let deadline = Date().addingTimeInterval(5)
        while failures.isEmpty, completions == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(completions, 0)
        guard try XCTUnwrap(failures.first) is PayabliPayInError.InvalidInput else {
            return XCTFail("Wrong error: \(failures)")
        }
        XCTAssertTrue(transport.sentKeys.isEmpty, "the blank reference was refused before sending")
    }

    func testASuccessLeavesNoTypedValue() async throws {
        transport.script = [.approved]
        let viewModel = cardViewModel()
        fillCard(viewModel)
        fillCustomer(viewModel)

        _ = try await viewModel.submit()

        XCTAssertEqual(typedValues(viewModel), [:], "a success ends the payment and everything typed for it")
        XCTAssertNil(viewModel.cardExpirationMonth)
        XCTAssertNil(viewModel.cardExpirationYear)
        XCTAssertEqual(viewModel.rejectedFields, [])
        XCTAssertNil(viewModel.failureMessage)
    }

    func testASuccessPutsTheAccountTypeAndHolderTypePicksBack() async throws {
        transport.script = [.approved]
        let viewModel = PayabliPayInViewModel(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.bankAccount], defaultMethod: .bankAccount)
        )
        viewModel.accountHolder = "Jane Doe"
        viewModel.routingNumber = "123456780"
        viewModel.accountNumber = "1111111111111"
        viewModel.accountType = .savings
        viewModel.accountHolderType = .business

        _ = try await viewModel.submit()

        XCTAssertEqual(typedValues(viewModel), [:])
        XCTAssertEqual(viewModel.accountType, .checking, "the next payer's account is not sent as the last payer's type")
        XCTAssertEqual(viewModel.accountHolderType, .personal)
    }

    func testASuccessLandingAfterTheFormIsHandedAnotherFlowLeavesWhatThePayerEnteredForIt() async throws {
        let held = HeldResponseTransport(body: HeldResponseTransport.approved)
        let first = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: held)
        let viewModel = PayabliPayInViewModel(
            component: first,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card, .bankAccount], defaultMethod: .card)
        )
        fillCard(viewModel)
        let submission = Task { try await viewModel.submit() }
        let sent = await held.waitForRequest()
        XCTAssertTrue(sent, "the submission reached the transport")

        viewModel.update(
            component: flow,
            operation: viewModel.operation,
            configuration: viewModel.configuration,
            labels: viewModel.labels
        )
        fillCustomer(viewModel)
        viewModel.accountType = .savings
        viewModel.accountHolderType = .business
        await held.release()
        _ = try await submission.value

        XCTAssertEqual(typedValues(viewModel), [
            "accountHolder": "Jane Doe",
            "firstName": "Jane",
            "lastName": "Doe",
            "customerNumber": "C-100",
            "billingEmail": "jane@example.com",
            "billingZip": "54321"
        ], "the success ends the first flow's payment, not the one entered for the flow on screen")
        XCTAssertEqual(viewModel.accountType, .savings)
        XCTAssertEqual(viewModel.accountHolderType, .business)
    }

    func testAFailureLandingAfterTheFormIsHandedAnotherFlowLeavesWhatThePayerEnteredForIt() async {
        let held = HeldResponseTransport(body: HeldResponseTransport.declined)
        let first = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: held)
        let viewModel = PayabliPayInViewModel(
            component: first,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)
        let submission = Task { try await viewModel.submit() }
        let sent = await held.waitForRequest()
        XCTAssertTrue(sent, "the submission reached the transport")

        viewModel.update(
            component: flow,
            operation: viewModel.operation,
            configuration: viewModel.configuration,
            labels: viewModel.labels
        )
        viewModel.cardNumber = "5555555555554444"
        viewModel.cardCvv = "456"
        let entered = (viewModel.cardNumber, viewModel.cardCvv)
        await held.release()
        let failure = await PayInFixture.failure { _ = try await submission.value }

        XCTAssertEqual((failure as? any PayabliError)?.type, .paymentDeclined)
        XCTAssertFalse(entered.0.isEmpty)
        XCTAssertEqual(viewModel.cardNumber, entered.0, "the decline is the first flow's; nothing has happened to this payment")
        XCTAssertEqual(viewModel.cardCvv, entered.1)
    }

    func testAFailureLandingOnTheFlowItWasSentFromEmptiesTheNumbers() async {
        let held = HeldResponseTransport(body: HeldResponseTransport.declined)
        let viewModel = PayabliPayInViewModel(
            component: PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: held),
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
        fillCard(viewModel)
        let submission = Task { try await viewModel.submit() }
        let sent = await held.waitForRequest()
        XCTAssertTrue(sent, "the submission reached the transport")
        await held.release()
        _ = await PayInFixture.failure { _ = try await submission.value }

        XCTAssertEqual(viewModel.cardNumber, "", "the service may have acted on the numbers sent")
        XCTAssertEqual(viewModel.cardCvv, "")
    }

    func testADeclineKeepsTheCustomerFieldsAndDropsTheCardNumbers() async {
        transport.script = [.declined]
        let viewModel = cardViewModel()
        fillCard(viewModel)
        fillCustomer(viewModel)

        _ = await PayInFixture.failure { _ = try await viewModel.submit() }

        XCTAssertEqual(typedValues(viewModel), [
            "cardholderName": "Jane Doe",
            "cardZip": "12345",
            "accountHolder": "Jane Doe",
            "firstName": "Jane",
            "lastName": "Doe",
            "customerNumber": "C-100",
            "billingEmail": "jane@example.com",
            "billingZip": "54321"
        ], "the payer retries the same payment with the customer fields kept")
    }

    private func cardViewModel() -> PayabliPayInViewModel {
        PayabliPayInViewModel(
            component: flow,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], defaultMethod: .card)
        )
    }

    private func fillCustomer(_ viewModel: PayabliPayInViewModel) {
        viewModel.accountHolder = "Jane Doe"
        viewModel.firstName = "Jane"
        viewModel.lastName = "Doe"
        viewModel.customerNumber = "C-100"
        viewModel.billingEmail = "jane@example.com"
        viewModel.billingZip = "54321"
    }

    /// Every value the payer can type, by name, leaving out the empty ones.
    private func typedValues(_ viewModel: PayabliPayInViewModel) -> [String: String] {
        [
            "cardholderName": viewModel.cardholderName,
            "cardNumber": viewModel.cardNumber,
            "cardExpiration": viewModel.cardExpiration,
            "cardCvv": viewModel.cardCvv,
            "cardZip": viewModel.cardZip,
            "accountHolder": viewModel.accountHolder,
            "routingNumber": viewModel.routingNumber,
            "accountNumber": viewModel.accountNumber,
            "firstName": viewModel.firstName,
            "lastName": viewModel.lastName,
            "customerNumber": viewModel.customerNumber,
            "billingEmail": viewModel.billingEmail,
            "billingZip": viewModel.billingZip
        ].filter { !$0.value.isEmpty }
    }

    private func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = "Jane Doe"
        viewModel.cardNumber = "4111111111111111"
        viewModel.cardExpiration = "12/30"
        viewModel.cardCvv = "123"
        viewModel.cardZip = "12345"
    }
}

/// Holds each call's response until released, so a test can act while a submission is in flight.
private actor HeldResponseTransport: PayabliTransport {
    static let approved = #"{"code":"A0000","reason":"Approved","responseData":{"authCode":"1","referenceId":"trans-1"}}"#
    static let declined = #"{"code":"D0001","reason":"Declined","explanation":"Declined by the issuer."}"#

    private let body: String
    private var requested = false
    private var responseWaiter: CheckedContinuation<Void, Never>?

    /// Creates a transport answering each call with `body` once released.
    ///
    /// - Parameter body: the service's answer, sent with a 200.
    init(body: String) {
        self.body = body
    }

    /// Waits until a call arrives, for at most five seconds.
    ///
    /// - Returns: whether a call arrived in time.
    func waitForRequest() async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !requested, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return requested
    }

    func release() {
        responseWaiter?.resume()
        responseWaiter = nil
    }

    func perform(_: PayabliRequest) async throws -> PayabliResponse {
        requested = true
        PayabliSendMark.current?.set()
        await withCheckedContinuation { responseWaiter = $0 }
        return PayabliResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
    }

    func performV2<T: Decodable & Sendable>(
        _: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        throw URLError(.notConnectedToInternet)
    }
}

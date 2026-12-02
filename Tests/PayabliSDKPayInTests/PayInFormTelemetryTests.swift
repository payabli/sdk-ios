@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// What the drawn form reports: that it appeared, that the payer submitted it, and each field the service refused,
/// with nothing the payer typed.
@MainActor
final class PayInFormTelemetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let recorder = FormEventRecorder()
    private var telemetry: TelemetryClient?

    func testAppearingReportsOnePresentedWithItsStepAndTypingReportsNoSecond() async throws {
        let viewModel = cardForm(on: flow(MockPaymentCaptureTransport(responseBody: "{}")))

        viewModel.appeared()
        fillCard(viewModel)
        viewModel.update(
            component: viewModel.component,
            operation: viewModel.operation,
            configuration: viewModel.configuration,
            labels: viewModel.labels
        )

        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.map(\.properties), [["step": "capture"]])
    }

    func testANewStepReportsTheFormPresentedAgain() async throws {
        let viewModel = cardForm(on: flow(MockPaymentCaptureTransport(responseBody: "{}")))
        viewModel.appeared()

        viewModel.update(
            component: viewModel.component,
            operation: .storePaymentMethod(),
            configuration: viewModel.configuration,
            labels: viewModel.labels
        )

        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.map { $0.properties["step"] }, ["capture", "store_method"])
    }

    func testSubmittingReportsSubmittedWithItsStepBeforeAnythingIsSent() async throws {
        let transport = ArrivalClockTransport()
        let viewModel = cardForm(on: flow(transport))
        viewModel.appeared()
        fillCard(viewModel)

        _ = await PayInFixture.failure { _ = try await viewModel.submit() }

        let submitted = try await events(named: "form.submitted")
        XCTAssertEqual(submitted.map(\.properties), [["step": "capture"]])
        let arrival = try XCTUnwrap(transport.firstArrival, "the submission reached the transport")
        XCTAssertLessThanOrEqual(try XCTUnwrap(submitted.first).timestamp, arrival, "reported before the send")
    }

    /// Every way a submission ends, and the fields it reports: one event per field the payer types, whatever refused
    /// it, and none for the amount, a fee or a failure that blames no field.
    func testEachWayASubmissionEndsReportsOneValidationErrorPerPayerTypedField() async throws {
        let held = HeldRefusalTransport(body: Self.refusal(naming: ["paymentDetails.totalAmount"]))
        for testCase in submissionEndings(held: held) {
            PayInKeyStore.process.forgetHeld()
            let recorder = FormEventRecorder()
            let viewModel = PayabliPayInViewModel(
                component: flow(testCase.transport, recorder: recorder),
                operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
                configuration: PayabliPayInFormConfiguration(allowedMethods: [.card], requiredFields: testCase.requiredFields)
            )
            viewModel.appeared()
            fillCard(viewModel)
            testCase.edit(viewModel)

            if let submit = testCase.submit {
                await submit(viewModel)
            } else {
                _ = await PayInFixture.failure { _ = try await viewModel.submit() }
            }

            let refused = try await events(named: "form.validationError", from: recorder)
            XCTAssertEqual(refused.compactMap { $0.properties["field"] }.sorted(), testCase.reported, testCase.name)
            XCTAssertTrue(
                refused.allSatisfy { $0.properties == ["field": $0.properties["field"] ?? "", "reason": "notAccepted"] },
                testCase.name
            )
        }
    }

    func testARefusedAmountOrFeeReportsNoValidationError() async throws {
        let viewModel = cardForm(on: flow(MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: Self.refusal(naming: [
                "paymentDetails.totalAmount", "paymentDetails.serviceFee", "paymentDetails.surchargeFee"
            ])
        )))
        viewModel.appeared()
        fillCard(viewModel)

        _ = await PayInFixture.failure { _ = try await viewModel.submit() }

        let refused = try await events(named: "form.validationError")
        XCTAssertEqual(refused.map(\.properties), [])
        let completed = try await events(named: "payin.capture.completed")
        XCTAssertEqual(completed.count, 1, "the operation's own event reports the refusal")
    }

    func testARefusalLandingAfterTheFormIsHandedAnotherFlowIsStillReported() async throws {
        let held = HeldRefusalTransport(body: Self.refusal(naming: ["paymentMethod.cardnumber"]))
        let viewModel = cardForm(on: flow(held))
        viewModel.appeared()
        fillCard(viewModel)
        let submission = Task { try await viewModel.submit() }
        await held.waitForRequest()

        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        viewModel.update(
            component: other,
            operation: viewModel.operation,
            configuration: viewModel.configuration,
            labels: viewModel.labels
        )
        await held.release()
        _ = await submission.result

        XCTAssertEqual(viewModel.rejectedFields, [], "the refusal marks nothing on the flow handed since")
        let refused = try await events(named: "form.validationError")
        XCTAssertEqual(refused.map(\.properties), [["field": "card_number", "reason": "notAccepted"]])
    }

    func testNoPropertyCarriesWhatThePayerTyped() async {
        let viewModel = cardForm(on: flow(MockPaymentCaptureTransport(
            statusCode: 400,
            responseBody: Self.refusal(naming: ["paymentMethod.cardnumber", "paymentMethod.cardHolder"])
        )))
        viewModel.appeared()
        fillCard(viewModel)

        _ = await PayInFixture.failure { _ = try await viewModel.submit() }

        await TelemetryRecorders.settled()
        await telemetry?.flush()
        let values = await recorder.events.flatMap(\.properties.values)
        XCTAssertFalse(values.isEmpty)
        let held = [viewModel.cardNumber, viewModel.cardholderName, viewModel.cardZip]
        XCTAssertNotEqual(viewModel.cardNumber, Self.cardNumber, "the form holds the number formatted")
        for typed in [Self.cardNumber, Self.holderName, Self.postalCode] + held {
            XCTAssertFalse(values.contains { $0.contains(typed) }, "\(typed) reached a property")
        }
    }

    func testEachOperationReportsItsStepWord() {
        let words = Dictionary(uniqueKeysWithValues: PayabliPayInOperation.Kind.allCases.map { ($0, $0.step) })

        XCTAssertEqual(words, [.capture: "capture", .authorize: "authorize", .storePaymentMethod: "store_method"])
    }

    func testEveryFieldIsReportedByItsNameInSnakeSubmissionEnding() {
        let names = Dictionary(uniqueKeysWithValues: PayabliPayInField.allCases.map { ($0, $0.telemetryName) })

        XCTAssertEqual(names, [
            .cardholderName: "cardholder_name",
            .cardNumber: "card_number",
            .cardExpiration: "card_expiration",
            .cardSecurityCode: "card_security_code",
            .cardPostalCode: "card_postal_code",
            .accountHolder: "account_holder",
            .routingNumber: "routing_number",
            .accountNumber: "account_number",
            .accountType: "account_type",
            .accountHolderType: "account_holder_type",
            .firstName: "first_name",
            .lastName: "last_name",
            .customerNumber: "customer_number",
            .billingEmail: "billing_email",
            .billingPostalCode: "billing_postal_code",
            .amount: "amount",
            .serviceFee: "service_fee",
            .surchargeFee: "surcharge_fee"
        ])
    }

    // MARK: - Support

    /// The ways a submission ends, each with the fields it must report, sorted.
    ///
    /// - Parameter held: the transport the second-submit case holds the first submission on.
    /// - Returns: the service's answers, then the refusals made before anything is sent.
    private func submissionEndings(held: HeldRefusalTransport) -> [SubmissionEnding] {
        serviceAnswers() + refusalsBeforeSending(held: held)
    }

    private func serviceAnswers() -> [SubmissionEnding] {
        [
            SubmissionEnding(
                name: "service refuses two typed fields",
                transport: MockPaymentCaptureTransport(
                    statusCode: 400,
                    responseBody: Self.refusal(naming: ["paymentMethod.cardnumber", "paymentMethod.cardHolder"])
                ),
                reported: ["card_number", "cardholder_name"]
            ),
            SubmissionEnding(
                name: "service refuses a field the form does not draw",
                transport: MockPaymentCaptureTransport(statusCode: 400, responseBody: Self.refusal(naming: ["customerData.billingEmail"])),
                reported: ["billing_email"]
            ),
            SubmissionEnding(
                name: "service refuses the amount and both fees",
                transport: MockPaymentCaptureTransport(statusCode: 400, responseBody: Self.refusal(naming: [
                    "paymentDetails.totalAmount", "paymentDetails.serviceFee", "paymentDetails.surchargeFee"
                ])),
                reported: []
            ),
            SubmissionEnding(
                name: "service refuses a typed field and the amount",
                transport: MockPaymentCaptureTransport(
                    statusCode: 400,
                    responseBody: Self.refusal(naming: ["paymentMethod.cardnumber", "paymentDetails.totalAmount"])
                ),
                reported: ["card_number"]
            ),
            SubmissionEnding(
                name: "the payment is declined",
                transport: MockPaymentCaptureTransport(
                    statusCode: 402,
                    responseBody: #"{"code":"D0200","reason":"Insufficient Funds","data":null,"token":null}"#
                ),
                reported: []
            ),
            SubmissionEnding(
                name: "the service fails",
                transport: MockPaymentCaptureTransport(statusCode: 500, responseBody: "{}"),
                reported: []
            ),
            SubmissionEnding(name: "nothing answers", transport: ArrivalClockTransport(), reported: [])
        ]
    }

    private func refusalsBeforeSending(held: HeldRefusalTransport) -> [SubmissionEnding] {
        [
            SubmissionEnding(
                name: "the SDK refuses a field before sending",
                edit: { $0.cardNumber = "4111111111111112" },
                reported: ["card_number"]
            ),
            SubmissionEnding(
                name: "a required field is left empty",
                requiredFields: [.cardPostalCode],
                edit: { $0.cardZip = "" },
                reported: ["card_postal_code"]
            ),
            SubmissionEnding(
                name: "a second submit while the first is sent",
                transport: held,
                submit: { viewModel in
                    let first = Task { try await viewModel.submit() }
                    await held.waitForRequest()
                    _ = await PayInFixture.failure { _ = try await viewModel.submit() }
                    await held.release()
                    _ = await first.result
                },
                reported: []
            )
        ]
    }

    private static let cardNumber = "4111111111111111"
    private static let holderName = "Jane Doe"
    private static let postalCode = "33139"

    private func flow(_ transport: any PayabliTransport, recorder: FormEventRecorder? = nil) -> PayabliPayIn {
        let telemetry = TelemetryClient(
            configuration: .init(entry: "entry", environment: "sandbox"),
            transport: recorder ?? self.recorder,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            lifecycle: NoBackgrounding(),
            deviceId: { nil },
            queued: []
        )
        self.telemetry = telemetry
        TelemetryRecorders.install(telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        return PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)
    }

    private func cardForm(on payIn: PayabliPayIn) -> PayabliPayInViewModel {
        PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card])
        )
    }

    private func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = Self.holderName
        viewModel.cardNumber = Self.cardNumber
        viewModel.cardExpiration = "02/30"
        viewModel.cardCvv = "123"
        viewModel.cardZip = Self.postalCode
    }

    /// The events of one name the form reported, in the order they were made.
    private func events(named name: String, from recorder: FormEventRecorder? = nil) async throws -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await telemetry?.flush()
        return await (recorder ?? self.recorder).events.filter { $0.event == name }.sorted { $0.timestamp < $1.timestamp }
    }

    private static func refusal(naming parameters: [String]) -> String {
        let errors = parameters
            .map { #""\#($0)":[{"message":"Not a valid value.","suggestion":"Check the value."}]"# }
            .joined(separator: ",")
        return """
        {"type":"about:blank","title":"Bad Request","status":400,"detail":"Invalid parameter",\
        "instance":"/api/v2/MoneyIn/getpaid","code":"E7002","errors":{\(errors)},"token":null}
        """
    }
}

/// One way a form submission ends, and the `form.validationError` fields it reports.
@MainActor
private struct SubmissionEnding {
    let name: String
    var transport: any PayabliTransport = MockPaymentCaptureTransport(responseBody: "{}")
    var requiredFields: Set<PayabliPayInField> = []
    var edit: (PayabliPayInViewModel) -> Void = { _ in }
    var submit: ((PayabliPayInViewModel) async -> Void)?
    let reported: [String]
}

/// Records every event the client sends.
private actor FormEventRecorder: TelemetryTransport {
    private(set) var events: [TelemetryEvent] = []

    func send(_ batch: [TelemetryEvent]) async -> TelemetrySendOutcome {
        events += batch
        return .delivered
    }
}

/// Notes when the first request arrived, and answers every request as lost.
private final class ArrivalClockTransport: PayabliTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var arrival: Date?

    var firstArrival: Date? {
        lock.withLock { arrival }
    }

    func perform(_: PayabliRequest) async throws -> PayabliResponse {
        lock.withLock {
            if arrival == nil {
                arrival = Date()
            }
        }
        throw URLError(.timedOut)
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding _: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        _ = try await perform(request)
        throw URLError(.timedOut)
    }
}

/// An app that never leaves the foreground.
private struct NoBackgrounding: AppLifecycle {
    func backgroundings() -> AsyncStream<BackgroundWindow> {
        AsyncStream { _ in }
    }
}

/// Holds the capture's response until ``release()``, then answers it with a 400 refusal.
private actor HeldRefusalTransport: PayabliTransport {
    private let refusal: MockPaymentCaptureTransport
    private var requestArrived = false
    private var requestWaiter: CheckedContinuation<Void, Never>?
    private var responseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    init(body: String) {
        refusal = MockPaymentCaptureTransport(statusCode: 400, responseBody: body)
    }

    func waitForRequest() async {
        guard !requestArrived else { return }
        await withCheckedContinuation { requestWaiter = $0 }
    }

    func release() {
        released = true
        responseWaiter?.resume()
        responseWaiter = nil
    }

    private func arrive() async {
        requestArrived = true
        requestWaiter?.resume()
        requestWaiter = nil
        if !released {
            await withCheckedContinuation { responseWaiter = $0 }
        }
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        await arrive()
        return try await refusal.perform(request)
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding type: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        await arrive()
        return try await refusal.performV2(request, decoding: type)
    }
}

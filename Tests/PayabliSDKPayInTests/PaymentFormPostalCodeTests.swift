@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// The form's postal code fields take a five-digit ZIP: a shown field holding anything else carries "Enter 5 digits",
/// keeps the form from submitting, and is refused before anything is sent.
@MainActor
final class PaymentFormPostalCodeTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    // MARK: - The filter

    func testThePostalCodeFieldsKeepTheFirstFiveAsciiDigits() {
        let viewModel = form(on: SendCountTransport(), showingBillingZip: true)
        let cases: [(typed: String, kept: String)] = [
            ("12345-6789", "12345"), ("A1A 1A1", "111"), ("１２３４５", ""), ("123456789", "12345"), ("00501", "00501")
        ]
        for (typed, kept) in cases {
            XCTAssertEqual(viewModel.limitPostalCode(typed), kept, typed)
            viewModel.cardZip = typed
            XCTAssertEqual(viewModel.cardZip, kept, typed)
            viewModel.billingZip = typed
            XCTAssertEqual(viewModel.billingZip, kept, typed)
        }
    }

    // MARK: - The form's own rule, for a value the filter did not write

    func testAShownCardPostalCodeThatIsNotAZipShowsTheMessageBlocksSubmitAndIsRefused() async {
        for value in ["1234", "12a45", "123456", "12-45"] {
            let transport = SendCountTransport()
            let viewModel = form(on: transport)
            fillCard(viewModel)
            viewModel.cardZipStorage = value

            XCTAssertEqual(viewModel.postalCodeValidationMessage(for: .cardPostalCode), "Enter 5 digits", value)
            XCTAssertFalse(viewModel.canSubmit, value)
            await assertRefused(
                viewModel,
                field: "paymentMethod.cardzip",
                reason: "Postal code must be 5 digits.",
                value: value
            )
            let count = await transport.count
            XCTAssertEqual(count, 0, "\(value) reached the transport")
            XCTAssertNotNil(viewModel.failureMessage, value)
        }
    }

    func testAShownBillingPostalCodeThatIsNotAZipShowsTheMessageBlocksSubmitAndIsRefused() async {
        for value in ["1234", "12a45", "123456", "12-45"] {
            let transport = SendCountTransport()
            let viewModel = form(on: transport, showingBillingZip: true)
            fillCard(viewModel)
            viewModel.cardZip = "33139"
            viewModel.billingZipStorage = value

            XCTAssertEqual(viewModel.postalCodeValidationMessage(for: .billingPostalCode), "Enter 5 digits", value)
            XCTAssertNil(viewModel.postalCodeValidationMessage(for: .cardPostalCode), value)
            XCTAssertFalse(viewModel.canSubmit, value)
            await assertRefused(
                viewModel,
                field: "customerData.billingZip",
                reason: "Billing postal code must be 5 digits.",
                value: value
            )
            let count = await transport.count
            XCTAssertEqual(count, 0, "\(value) reached the transport")
        }
    }

    func testAZipBlankOrHiddenFieldShowsNoMessage() {
        let viewModel = form(on: SendCountTransport())
        for value in ["", "   ", "12345", " 12345 "] {
            viewModel.cardZipStorage = value
            XCTAssertNil(viewModel.postalCodeValidationMessage(for: .cardPostalCode), value.debugDescription)
        }
        viewModel.billingZipStorage = "1234"
        XCTAssertNil(viewModel.postalCodeValidationMessage(for: .billingPostalCode), "a hidden field shows a message")
    }

    func testAServiceMarkedPostalCodeEditedToFourDigitsShowsTheMessageAndAFifthDigitClearsIt() {
        let viewModel = form(on: SendCountTransport())
        fillCard(viewModel)
        viewModel.cardZip = "33139"
        viewModel.rejectedFields = [.cardPostalCode]
        XCTAssertFalse(viewModel.canSubmit)

        viewModel.cardZip = "3313"
        XCTAssertEqual(viewModel.postalCodeValidationMessage(for: .cardPostalCode), "Enter 5 digits")
        XCTAssertFalse(viewModel.canSubmit)

        viewModel.cardZip = "33130"
        XCTAssertNil(viewModel.postalCodeValidationMessage(for: .cardPostalCode))
        XCTAssertTrue(viewModel.canSubmit)
    }

    func testClearingAFourDigitOptionalBillingZipReenablesSubmit() {
        let viewModel = form(on: SendCountTransport(), showingBillingZip: true)
        fillCard(viewModel)
        viewModel.cardZip = "33139"
        viewModel.billingZip = "1234"
        XCTAssertFalse(viewModel.canSubmit)

        viewModel.billingZip = ""
        XCTAssertTrue(viewModel.canSubmit)
    }

    /// On the bank tab the card's postal code is not shown, so a value held for it neither blocks nor is sent.
    func testACardPostalCodeHeldWhileOnTheBankTabIsNeitherCheckedNorSent() async throws {
        let transport = SendCountTransport()
        let viewModel = form(on: transport, methods: [.card, .bankAccount])
        viewModel.selectedMethod = .bankAccount
        fillBank(viewModel)
        viewModel.cardZipStorage = "1234"

        XCTAssertNil(viewModel.postalCodeValidationMessage(for: .cardPostalCode))
        XCTAssertTrue(viewModel.canSubmit)
        _ = try? await viewModel.submit()

        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.first?.body)) as? [String: Any])
        let paymentMethod = try XCTUnwrap(body["paymentMethod"] as? [String: Any])
        XCTAssertNil(paymentMethod["cardzip"])
    }

    // MARK: - Every cell, and the edit that moves each blocked one on

    /// Each cell also runs with the host's own billing postal code, which is sent as given and is never checked: it
    /// neither fills a required billing field nor stands in for the field's own value. A blocked cell is read from the
    /// hosted form: the message drawn under each postal code field, the drawn submit button, and an edit typed into
    /// the drawn field that turns that button on.
    func testEveryPostalCodeCellSubmitsOnlyWithZipsAndEachBlockedCellHasAnEditThatMovesItOn() async throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        try checkServiceMarkedZipEditedToFourDigits()
        for method in [PayabliPayInMethodType.card, .bankAccount] {
            for cardZip in ["", "1234", "12345"] {
                for billing in BillingCell.allCases {
                    for hostZip in [nil, "host-33139"] {
                        try await check(method: method, cardZip: cardZip, billing: billing, hostZip: hostZip)
                    }
                }
            }
        }
    }

    private func check(
        method: PayabliPayInMethodType,
        cardZip: String,
        billing: BillingCell,
        hostZip: String?
    ) async throws {
        let name = "\(method) card zip \(cardZip.debugDescription) billing \(billing) host zip \(hostZip ?? "none")"
        let transport = SendCountTransport()
        let viewModel = form(
            on: transport,
            methods: [.card, .bankAccount],
            showingBillingZip: billing.isShown,
            requiredFields: billing.isRequired ? [.billingPostalCode] : [],
            hostZip: hostZip
        )
        viewModel.selectedMethod = method
        let cardBlocks = method == .card && cardZip != "12345"
        let billingBlocks = billing.isShown && (billing.value.isEmpty ? billing.isRequired : billing.value != "12345")
        let expected = !cardBlocks && !billingBlocks
        // A blocked cell is drawn, so the field that unblocks it is read from the screen.
        let hosted = expected ? nil : HostedPostalForm(viewModel: viewModel)
        hosted?.render { hosted?.textField(method == .card ? .cardholderName : .accountHolder) != nil }
        if method == .card {
            fillCard(viewModel)
        } else {
            fillBank(viewModel)
        }
        viewModel.cardZipStorage = cardZip
        viewModel.billingZipStorage = billing.value
        XCTAssertEqual(viewModel.canSubmit, expected, name)

        guard let hosted else {
            _ = try? await viewModel.submit()
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 1, name)
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: XCTUnwrap(requests.first?.body)) as? [String: Any],
                name
            )
            let typed = billing.isShown && !billing.value.isEmpty ? billing.value : nil
            XCTAssertEqual((body["customerData"] as? [String: Any])?["billingZip"] as? String, typed ?? hostZip, name)
            return
        }
        defer { hosted.close() }
        // Read before the refused submit below, which marks the field it names.
        let drawnMessages: [(PayabliPayInField, String?)] = [
            (.cardPostalCode, method == .card ? Self.message(for: cardZip) : nil),
            (.billingPostalCode, billing.isShown ? Self.message(for: billing.value) : nil)
        ]
        assertDrawnBlocked(hosted, messages: drawnMessages, name: name)

        do {
            _ = try await viewModel.submit()
            XCTFail("\(name) was submitted")
        } catch is PayabliPayInError.InvalidInput {}
        let count = await transport.count
        XCTAssertEqual(count, 0, name)

        let unblocking = (cardBlocks ? [PayabliPayInField.cardPostalCode] : []) + (billingBlocks ? [.billingPostalCode] : [])
        for field in unblocking {
            let textField = hosted.textField(field)
            XCTAssertNotNil(textField, "\(name) draws no \(field.rawValue) field")
            XCTAssertTrue(textField?.isEnabled ?? false, "\(name) draws \(field.rawValue) disabled")
            hosted.type("12345", into: field)
        }
        hosted.render { hosted.drawnSubmitIsEnabled == true }
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, true, "\(name) has no edit that moves it on")
    }

    /// Reads a blocked cell from the hosted form: the message drawn under each postal code field, and the submit button
    /// drawn off.
    private func assertDrawnBlocked(
        _ hosted: HostedPostalForm,
        messages: [(PayabliPayInField, String?)],
        name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        hosted.render {
            messages.allSatisfy { hosted.drawnMessage(for: $0.0) == $0.1 } && hosted.drawnSubmitIsEnabled == false
        }
        for (field, message) in messages {
            XCTAssertEqual(hosted.drawnMessage(for: field), message, "\(name) under \(field.rawValue)", file: file, line: line)
        }
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, false, "\(name) draws submit enabled, or none", file: file, line: line)
    }

    /// A postal code the service marked, edited by the payer to four digits, draws "Enter 5 digits" and keeps submit
    /// off; a fifth digit typed clears both.
    private func checkServiceMarkedZipEditedToFourDigits() throws {
        let name = "service-marked ZIP edited to 4 digits"
        let viewModel = form(on: SendCountTransport())
        let hosted = HostedPostalForm(viewModel: viewModel)
        defer { hosted.close() }
        hosted.render { hosted.textField(.cardPostalCode) != nil }
        fillCard(viewModel)
        viewModel.cardZip = "33139"
        viewModel.rejectedFields = [.cardPostalCode]
        hosted.render { hosted.textField(.cardPostalCode)?.text?.count == 5 && hosted.drawnSubmitIsEnabled == false }
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, false, name)

        XCTAssertTrue(hosted.type("", into: .cardPostalCode, replacing: NSRange(location: 4, length: 1)), name)
        hosted.render { hosted.drawnMessage(for: .cardPostalCode) == "Enter 5 digits" }
        XCTAssertEqual(viewModel.cardZip, "3313", name)
        XCTAssertEqual(hosted.drawnMessage(for: .cardPostalCode), "Enter 5 digits", name)
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, false, name)

        hosted.type("0", into: .cardPostalCode, replacing: NSRange(location: 4, length: 0))
        hosted.render { hosted.drawnSubmitIsEnabled == true && hosted.drawnMessage(for: .cardPostalCode) == nil }
        XCTAssertNil(hosted.drawnMessage(for: .cardPostalCode), name)
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, true, "\(name) has no edit that moves it on")
    }

    /// The message a shown postal code field draws for a value.
    private static func message(for value: String) -> String? {
        value.isEmpty || value == "12345" ? nil : "Enter 5 digits"
    }

    // MARK: - The submit button's hint

    func testTheSubmitHintSaysToEditAFieldThatShowsAMessage() {
        XCTAssertEqual(
            PayabliPayInAccessibility.submitHint(canSubmit: false, hasMarkedField: false, showsFieldMessage: true),
            "Edit the fields that were not accepted before submitting."
        )
        XCTAssertEqual(
            PayabliPayInAccessibility.submitHint(canSubmit: false, hasMarkedField: false, showsFieldMessage: false),
            "Complete required fields before submitting."
        )
        XCTAssertEqual(
            PayabliPayInAccessibility.submitHint(canSubmit: true, hasMarkedField: false, showsFieldMessage: false),
            ""
        )

        let viewModel = form(on: SendCountTransport())
        fillCard(viewModel)
        viewModel.cardZip = "1234"
        XCTAssertTrue(viewModel.hasFieldMessageOnScreen)
        viewModel.cardZip = "12345"
        XCTAssertFalse(viewModel.hasFieldMessageOnScreen)
        viewModel.cardNumber = "4111111111111112"
        XCTAssertTrue(viewModel.hasFieldMessageOnScreen, "the card number's message is a field message too")
    }

    // MARK: - Support

    private enum BillingCell: CaseIterable, CustomStringConvertible {
        case hidden
        case optionalBlank, optionalFour, optionalFive, optionalStoredSix
        case requiredBlank, requiredFour, requiredFive

        var isShown: Bool {
            self != .hidden
        }

        var isRequired: Bool {
            [.requiredBlank, .requiredFour, .requiredFive].contains(self)
        }

        var value: String {
            switch self {
            case .hidden, .optionalBlank, .requiredBlank: ""
            case .optionalFour, .requiredFour: "1234"
            case .optionalFive, .requiredFive: "12345"
            case .optionalStoredSix: "123456"
            }
        }

        var description: String {
            switch self {
            case .hidden: "hidden"
            case .optionalBlank: "optional blank"
            case .optionalFour: "optional 4"
            case .optionalFive: "optional 5"
            case .optionalStoredSix: "optional stored 6"
            case .requiredBlank: "required blank"
            case .requiredFour: "required 4"
            case .requiredFive: "required 5"
            }
        }
    }

    private func form(
        on transport: SendCountTransport,
        methods: [PayabliPayInMethodType] = [.card],
        showingBillingZip: Bool = false,
        requiredFields: Set<PayabliPayInField> = [],
        hostZip: String? = nil
    ) -> PayabliPayInViewModel {
        let extra: [PayabliPayInField] = showingBillingZip ? [.billingPostalCode] : []
        return PayabliPayInViewModel(
            component: PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport),
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                customerData: hostZip.map { PayabliPayInCustomerData(billingZip: $0) }
            )),
            configuration: PayabliPayInFormConfiguration(
                allowedMethods: methods,
                cardFieldOrder: PayabliPayInFormConfiguration.defaultCardFieldOrder + extra,
                bankFieldOrder: PayabliPayInFormConfiguration.defaultBankFieldOrder + extra,
                requiredFields: requiredFields
            )
        )
    }

    private func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = "Jane Doe"
        viewModel.cardNumber = "4111111111111111"
        viewModel.cardExpiration = "02/37"
        viewModel.cardCvv = "123"
    }

    private func fillBank(_ viewModel: PayabliPayInViewModel) {
        viewModel.accountHolder = "Jane Doe"
        viewModel.routingNumber = "123456780"
        viewModel.accountNumber = "1111111111"
    }

    private func assertRefused(
        _ viewModel: PayabliPayInViewModel,
        field: String,
        reason: String,
        value: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await viewModel.submit()
            XCTFail("\(value) was submitted", file: file, line: line)
        } catch let refusal as PayabliPayInError.InvalidInput {
            XCTAssertEqual(refusal.field, field, value, file: file, line: line)
            XCTAssertEqual(refusal.reason, reason, value, file: file, line: line)
        } catch {
            XCTFail("Wrong error for \(value): \(error)", file: file, line: line)
        }
    }
}

/// Counts every request as it arrives and fails it after, so a request that reaches it counts as sent.
actor SendCountTransport: PayabliTransport {
    private(set) var requests: [PayabliRequest] = []

    var count: Int {
        requests.count
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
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

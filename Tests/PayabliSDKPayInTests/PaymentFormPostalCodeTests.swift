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
    /// neither fills a required billing field nor stands in for the field's own value. Read from the view model and the
    /// requests that reach the transport, so it runs wherever the drawn form cannot be read.
    func testEveryPostalCodeCellSubmitsOnlyWithZips() async throws {
        for cell in Cell.all {
            try await checkSent(cell)
        }
    }

    /// A blocked cell read from the hosted form: the message drawn under each postal code field, the drawn submit
    /// button, and an edit typed into the drawn field that turns that button on. A billing postal code stored at six
    /// digits is not a state the drawn form rests in, since the drawn field cuts it to five, so it is read on its own.
    func testEachBlockedPostalCodeCellIsDrawnBlockedAndHasAnEditThatMovesItOn() async throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        await checkServiceMarkedZipEditedToFourDigits()
        await checkSixStoredDigitsAreCutToFiveByTheDrawnField()
        for cell in Cell.all where !cell.isSendable && cell.billing != .optionalStoredSix {
            try await checkDrawn(cell)
        }
    }

    /// Submits a cell: a sendable one sends one request carrying the billing postal code, and a blocked one is refused
    /// with nothing sent.
    private func checkSent(_ cell: Cell) async throws {
        let transport = SendCountTransport()
        let viewModel = form(for: cell, on: transport)
        fill(viewModel, for: cell)
        XCTAssertEqual(viewModel.canSubmit, cell.isSendable, cell.name)

        guard cell.isSendable else {
            do {
                _ = try await viewModel.submit()
                XCTFail("\(cell.name) was submitted")
            } catch is PayabliPayInError.InvalidInput {}
            let count = await transport.count
            XCTAssertEqual(count, 0, cell.name)
            return
        }
        _ = try? await viewModel.submit()
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1, cell.name)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(requests.first?.body)) as? [String: Any],
            cell.name
        )
        let typed = cell.billing.isShown && !cell.billing.value.isEmpty ? cell.billing.value : nil
        XCTAssertEqual((body["customerData"] as? [String: Any])?["billingZip"] as? String, typed ?? cell.hostZip, cell.name)
    }

    /// Reads a blocked cell from the hosted form, then types the edit that moves it on.
    private func checkDrawn(_ cell: Cell) async throws {
        let transport = SendCountTransport()
        let viewModel = form(for: cell, on: transport)
        let hosted = HostedPostalForm(viewModel: viewModel)
        defer { hosted.close() }
        hosted.render { hosted.textField(cell.method == .card ? .cardholderName : .accountHolder) != nil }
        fill(viewModel, for: cell)
        await letTheMainQueueRun(hosted)
        XCTAssertFalse(viewModel.canSubmit, cell.name)

        // Read before the refused submit below. A refusal the form raises itself, for a required field left blank or a
        // postal code that is not a ZIP, marks no field and puts up the failure message; the card's own refusal of a
        // blank card postal code marks that field instead.
        let drawnMessages: [(PayabliPayInField, String?)] = [
            (.cardPostalCode, cell.method == .card ? Self.message(for: cell.cardZip) : nil),
            (.billingPostalCode, cell.billing.isShown ? Self.message(for: cell.billing.value) : nil)
        ]
        assertDrawnBlocked(hosted, messages: drawnMessages, name: cell.name)

        do {
            _ = try await viewModel.submit()
            XCTFail("\(cell.name) was submitted")
        } catch is PayabliPayInError.InvalidInput {}
        let count = await transport.count
        XCTAssertEqual(count, 0, cell.name)
        let formRefuses = (cell.billing.isRequired && cell.billing.value.isEmpty) || drawnMessages.contains { $0.1 != nil }
        let marked: Set<PayabliPayInField> = !formRefuses && cell.method == .card && cell.cardZip.isEmpty ? [.cardPostalCode] : []
        XCTAssertEqual(viewModel.rejectedFields, marked, cell.name)
        XCTAssertEqual(viewModel.failureMessage != nil, marked.isEmpty, "\(cell.name) failure message")

        let unblocking = (cell.cardBlocks ? [PayabliPayInField.cardPostalCode] : [])
            + (cell.billingBlocks ? [.billingPostalCode] : [])
        for field in unblocking {
            let textField = hosted.textField(field)
            XCTAssertNotNil(textField, "\(cell.name) draws no \(field.rawValue) field")
            XCTAssertTrue(textField?.isEnabled ?? false, "\(cell.name) draws \(field.rawValue) disabled")
            hosted.type("12345", into: field)
        }
        await letTheMainQueueRun(hosted)
        hosted.render { hosted.drawnSubmitIsEnabled == true }
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, true, "\(cell.name) has no edit that moves it on")
    }

    /// Lets the work the drawn form handed to the main queue run, and draws what it changed. An async test holds the
    /// main queue between its suspensions, so a write a drawn field hands back to it, such as a stored value cut to
    /// what the field keeps, waits until the test yields: without this a cell reads a value the form would change a
    /// turn later.
    private func letTheMainQueueRun(_ hosted: HostedPostalForm) async {
        for _ in 0 ..< 2 {
            await Task.yield()
            hosted.host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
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
    private func checkServiceMarkedZipEditedToFourDigits() async {
        let name = "service-marked ZIP edited to 4 digits"
        let viewModel = form(on: SendCountTransport())
        let hosted = HostedPostalForm(viewModel: viewModel)
        defer { hosted.close() }
        hosted.render { hosted.textField(.cardPostalCode) != nil }
        fillCard(viewModel)
        viewModel.cardZip = "33139"
        viewModel.rejectedFields = [.cardPostalCode]
        await letTheMainQueueRun(hosted)
        hosted.render { hosted.textField(.cardPostalCode)?.text?.count == 5 && hosted.drawnSubmitIsEnabled == false }
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, false, name)

        XCTAssertTrue(hosted.type("", into: .cardPostalCode, replacing: NSRange(location: 4, length: 1)), name)
        await letTheMainQueueRun(hosted)
        hosted.render { hosted.drawnMessage(for: .cardPostalCode) == "Enter 5 digits" }
        XCTAssertEqual(viewModel.cardZip, "3313", name)
        XCTAssertEqual(hosted.drawnMessage(for: .cardPostalCode), "Enter 5 digits", name)
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, false, name)

        hosted.type("0", into: .cardPostalCode, replacing: NSRange(location: 4, length: 0))
        await letTheMainQueueRun(hosted)
        hosted.render { hosted.drawnSubmitIsEnabled == true && hosted.drawnMessage(for: .cardPostalCode) == nil }
        XCTAssertNil(hosted.drawnMessage(for: .cardPostalCode), name)
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, true, "\(name) has no edit that moves it on")
    }

    /// A billing postal code stored at six digits, which only a test writes, is cut to five by the drawn field once the
    /// main queue runs: the message goes and the submit button turns on.
    private func checkSixStoredDigitsAreCutToFiveByTheDrawnField() async {
        let name = "billing postal code stored at 6 digits"
        let viewModel = form(on: SendCountTransport(), showingBillingZip: true)
        let hosted = HostedPostalForm(viewModel: viewModel)
        defer { hosted.close() }
        hosted.render { hosted.textField(.billingPostalCode) != nil }
        fillCard(viewModel)
        viewModel.cardZip = "12345"
        viewModel.billingZipStorage = "123456"

        await letTheMainQueueRun(hosted)
        hosted.render { hosted.drawnSubmitIsEnabled == true && hosted.drawnMessage(for: .billingPostalCode) == nil }
        XCTAssertEqual(viewModel.billingZip, "12345", name)
        XCTAssertNil(hosted.drawnMessage(for: .billingPostalCode), name)
        XCTAssertEqual(hosted.drawnSubmitIsEnabled, true, name)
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

    /// One cell of the outcome table: the tab shown, the card's postal code, the billing field, and the host's own
    /// billing postal code.
    private struct Cell {
        let method: PayabliPayInMethodType
        let cardZip: String
        let billing: BillingCell
        let hostZip: String?

        static var all: [Cell] {
            [PayabliPayInMethodType.card, .bankAccount].flatMap { method in
                ["", "1234", "12345"].flatMap { cardZip in
                    BillingCell.allCases.flatMap { billing in
                        [nil, "host-33139"].map { Cell(method: method, cardZip: cardZip, billing: billing, hostZip: $0) }
                    }
                }
            }
        }

        var name: String {
            "\(method) card zip \(cardZip.debugDescription) billing \(billing) host zip \(hostZip ?? "none")"
        }

        var cardBlocks: Bool {
            method == .card && cardZip != "12345"
        }

        var billingBlocks: Bool {
            billing.isShown && (billing.value.isEmpty ? billing.isRequired : billing.value != "12345")
        }

        var isSendable: Bool {
            !cardBlocks && !billingBlocks
        }
    }

    private func form(for cell: Cell, on transport: SendCountTransport) -> PayabliPayInViewModel {
        let viewModel = form(
            on: transport,
            methods: [.card, .bankAccount],
            showingBillingZip: cell.billing.isShown,
            requiredFields: cell.billing.isRequired ? [.billingPostalCode] : [],
            hostZip: cell.hostZip
        )
        viewModel.selectedMethod = cell.method
        return viewModel
    }

    /// Fills the cell's tab, then stores its postal codes past the filter.
    private func fill(_ viewModel: PayabliPayInViewModel, for cell: Cell) {
        if cell.method == .card {
            fillCard(viewModel)
        } else {
            fillBank(viewModel)
        }
        viewModel.cardZipStorage = cell.cardZip
        viewModel.billingZipStorage = cell.billing.value
    }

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

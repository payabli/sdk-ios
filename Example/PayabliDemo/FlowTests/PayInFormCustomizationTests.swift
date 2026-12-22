import PayabliSDKCore
import PayabliSDKPayIn
import XCTest

final class PayInFormCustomizationTests: XCTestCase {
    func testTheDefaultPresetIsTheSettingsTheScreenStartsOn() {
        let sdkDefault = PayabliPayInFormConfiguration()
        let preset = PayInFormCustomization(preset: .sdkDefault)

        XCTAssertEqual(preset, PayInFormCustomization())
        XCTAssertEqual(preset.activePreset, .sdkDefault)
        XCTAssertEqual(preset.look, .sdkDefault)
        XCTAssertFalse(preset.fixesHolderType)
        XCTAssertEqual(preset.methods, .cardAndBank)
        XCTAssertEqual(preset.startOn, .card)
        XCTAssertFalse(preset.showsCustomerSection)
        XCTAssertTrue(preset.groupsCardNumber)
        XCTAssertTrue(preset.masksAccountNumber)
        XCTAssertFalse(preset.labelsInsideFields)
        XCTAssertFalse(preset.hidesLabels)
        XCTAssertFalse(preset.usesCustomWording)
        XCTAssertFalse(preset.customerSectionFirst)
        XCTAssertFalse(preset.requiresCustomerNumber)
        XCTAssertFalse(preset.showsBillingPostalCode)
        XCTAssertFalse(preset.dashesExpiry)
        XCTAssertEqual(preset.cardBrandIconPlacement, sdkDefault.cardBrandIconPlacement)
        XCTAssertEqual(preset.failureMessagePlacement, sdkDefault.failureMessagePlacement)
        XCTAssertEqual(preset.inputSizing, .standard)
    }

    func testTheDefaultPresetHandsTheFormItsOwnWording() {
        let customization = PayInFormCustomization(preset: .sdkDefault)
        let configuration = customization.configuration(for: .capture)
        let labels = customization.labels(for: .capture)
        let sdkDefaultLabels = PayabliPayInFormLabels()

        XCTAssertEqual(configuration.allowedMethods, [.card, .bankAccount])
        XCTAssertEqual(configuration.labelLayout, .external)
        XCTAssertTrue(configuration.showsFieldLabels)
        XCTAssertEqual(labels.title, sdkDefaultLabels.title)
        XCTAssertEqual(labels.submitButton, sdkDefaultLabels.submitButton)
        XCTAssertEqual(configuration.inputSizing, PayabliPayInFormConfiguration().inputSizing)
        XCTAssertEqual(
            configuration.cardSections.map(\.title),
            PayabliPayInFormConfiguration().cardSections.map(\.title)
        )
        XCTAssertEqual(
            configuration.cardSections.map(\.fields),
            PayabliPayInFormConfiguration().cardSections.map(\.fields)
        )
        XCTAssertEqual(
            configuration.bankSections.map(\.fields),
            PayabliPayInFormConfiguration().bankSections.map(\.fields)
        )
        XCTAssertNil(configuration.accountHolderType)
        let style = customization.style
        XCTAssertEqual(style.accentColor, PayabliPayInFormStyle.default.accentColor)
        XCTAssertEqual(style.input.backgroundColor, PayabliPayInFormStyle.default.input.backgroundColor)
    }

    func testTheBillingPostalCodeSettingDrawsItAfterTheCardsOwnAndOnTheBankTab() {
        var customization = PayInFormCustomization()
        customization.showsBillingPostalCode = true

        let configuration = customization.configuration(for: .capture)
        let fields = configuration.cardSections.flatMap(\.fields)
        XCTAssertEqual(fields.firstIndex(of: .billingPostalCode), fields.firstIndex(of: .cardPostalCode).map { $0 + 1 })
        XCTAssertTrue(configuration.bankSections.flatMap(\.fields).contains(.billingPostalCode))

        customization.showsBillingPostalCode = false
        XCTAssertFalse(customization.configuration(for: .capture).bankSections.flatMap(\.fields).contains(.billingPostalCode))
    }

    func testTheBrandPreset() {
        let customization = PayInFormCustomization(preset: .brand)
        let configuration = customization.configuration(for: .capture)
        let labels = customization.labels(for: .capture)

        XCTAssertEqual(customization.activePreset, .brand)
        XCTAssertEqual(customization.look, .brand)
        XCTAssertEqual(customization.labels(for: .storedMethod).submitButton, "Save for later")
        XCTAssertEqual(configuration.labelLayout, .placeholder)
        XCTAssertEqual(labels.title, "Acme Checkout")
        XCTAssertEqual(labels.subtitle, "Secure payment, powered by Payabli")
        XCTAssertEqual(labels.label(for: .customerNumber), "Member ID")
        XCTAssertEqual(configuration.cardSections.map(\.title), ["About you", "Your card", "Order total"])
        XCTAssertEqual(labels.submitButton, "Pay now")
        XCTAssertEqual(configuration.cardSections.first?.fields, [.firstName, .lastName, .customerNumber, .billingEmail])
        XCTAssertTrue(configuration.requiredFields.contains(.customerNumber))
        XCTAssertEqual(configuration.formatting.expirationSeparator, "-")
        XCTAssertEqual(configuration.cardBrandIconPlacement, .trailing)
        XCTAssertEqual(configuration.failureMessagePlacement, .top)
        XCTAssertEqual(configuration.inputSizing.size(for: .cardNumber).height, 60)
    }

    func testTheMinimalPreset() {
        let customization = PayInFormCustomization(preset: .minimal)
        let configuration = customization.configuration(for: .capture)

        XCTAssertEqual(customization.activePreset, .minimal)
        XCTAssertEqual(customization.look, .compact)
        XCTAssertEqual(configuration.allowedMethods, [.card])
        XCTAssertFalse(configuration.showsFieldLabels)
        XCTAssertEqual(customization.labels(for: .capture).placeholder(for: .cardNumber), "Card number")
        XCTAssertFalse(configuration.cardSections.flatMap(\.fields).contains(.firstName))
        XCTAssertNil(configuration.cardSections.last?.title)
        XCTAssertFalse(configuration.formatting.insertsCardNumberSpaces)
        XCTAssertEqual(configuration.cardBrandIconPlacement, .hidden)
        XCTAssertEqual(configuration.failureMessagePlacement, .aboveSubmitButton)
        XCTAssertEqual(configuration.inputSizing.size(for: .cardNumber).height, 44)
    }

    func testAChangedSettingLeavesNoPresetActive() {
        var customization = PayInFormCustomization(preset: .brand)
        customization.look = .compact

        XCTAssertNil(customization.activePreset)
    }

    func testStartOnAppliesOnlyWhenBothMethodsAreOffered() {
        var customization = PayInFormCustomization()
        customization.startOn = .bankAccount

        XCTAssertEqual(customization.configuration(for: .capture).defaultMethod, .bankAccount)

        customization.methods = .cardOnly

        XCTAssertEqual(customization.configuration(for: .capture).defaultMethod, .card)
    }

    func testEachSettingReachesTheFormOnItsOwn() {
        var customization = PayInFormCustomization()
        customization.methods = .bankOnly
        customization.labelsInsideFields = true
        customization.dashesExpiry = true
        customization.groupsCardNumber = false
        customization.masksAccountNumber = false
        customization.cardBrandIconPlacement = .hidden
        customization.failureMessagePlacement = .aboveSubmitButton
        customization.inputSizing = .large

        let configuration = customization.configuration(for: .storedMethod)

        XCTAssertEqual(configuration.allowedMethods, [.bankAccount])
        XCTAssertEqual(configuration.labelLayout, .placeholder)
        XCTAssertEqual(configuration.formatting.expirationSeparator, "-")
        XCTAssertFalse(configuration.formatting.insertsCardNumberSpaces)
        XCTAssertFalse(configuration.formatting.masksAccountNumber)
        XCTAssertEqual(configuration.cardBrandIconPlacement, .hidden)
        XCTAssertEqual(configuration.failureMessagePlacement, .aboveSubmitButton)
        XCTAssertEqual(configuration.inputSizing.size(for: .routingNumber).height, 60)
    }

    func testTheCustomerSectionFollowsThePaymentUnlessMovedFirst() {
        var customization = PayInFormCustomization()
        customization.showsCustomerSection = true

        XCTAssertEqual(
            customization.configuration(for: .capture).cardSections.map(\.fields.first),
            [.cardholderName, .firstName, .amount]
        )

        customization.customerSectionFirst = true

        XCTAssertEqual(
            customization.configuration(for: .capture).cardSections.map(\.fields.first),
            [.firstName, .cardholderName, .amount]
        )
    }

    func testACaptureAndASaveNameTheSameSource() {
        let capture = PayInRequests.freshCapture(suppliesCustomer: false, source: PayInFormCustomization.source)

        XCTAssertEqual(capture.source, PayInFormCustomization.source)
        XCTAssertEqual(PayInFormCustomization.storeOptions.source, PayInFormCustomization.source)
    }

    func testAnAuthorizationOffersTheCardAlone() {
        var customization = PayInFormCustomization()
        customization.methods = .bankOnly
        customization.startOn = .bankAccount

        let configuration = customization.configuration(for: .authorize)

        XCTAssertEqual(configuration.allowedMethods, [.card])
        XCTAssertEqual(configuration.defaultMethod, .card)
    }

    func testAnAuthorizationsCustomWordingPlacesAHold() {
        let customization = PayInFormCustomization(preset: .brand)

        XCTAssertEqual(customization.labels(for: .authorize).submitButton, "Place hold")
        XCTAssertNil(PayInFormCustomization().labels(for: .authorize).submitButton)
    }

    /// A payer switching method under a held key would see a total the retry does not carry.
    func testAnOpenRetryOffersOnlyTheHeldAttemptsMethodAndSettlingItOffersEveryMethodAgain() {
        let customization = PayInFormCustomization()

        let held = customization.configuration(for: .capture, holding: .bankAccount)
        let settled = customization.configuration(for: .capture, holding: nil)

        XCTAssertEqual(held.allowedMethods, [.bankAccount])
        XCTAssertEqual(held.defaultMethod, .bankAccount)
        XCTAssertEqual(settled.allowedMethods, [.card, .bankAccount])
        XCTAssertEqual(settled.defaultMethod, .card)
    }

    /// A form built again while a retry is held opens on the held method and reports no change, so a second
    /// unknown outcome has to hold that method rather than the default.
    func testAFormBuiltAgainOnAHeldRetryHoldsTheMethodItOpensOn() {
        let customization = PayInFormCustomization()
        var shown = ShownFormMethod()

        shown.formBuilt(with: customization.configuration(for: .capture, holding: .bankAccount))

        XCTAssertEqual(shown.heldMethod(after: Self.unresolved, holding: .bankAccount), .bankAccount)
    }

    /// A new amount ends the hold without building the form again, and the form stays on the held method.
    func testAHoldEndedWithoutABuildKeepsTheMethodTheFormIsOn() {
        let customization = PayInFormCustomization()
        var shown = ShownFormMethod()
        shown.formBuilt(with: customization.configuration(for: .capture, holding: .bankAccount))

        _ = customization.configuration(for: .capture, holding: nil)

        XCTAssertEqual(shown.heldMethod(after: Self.unresolved, holding: nil), .bankAccount)
    }

    func testAMoveTheFormReportsIsTheMethodHeld() {
        var shown = ShownFormMethod()
        shown.formBuilt(with: PayInFormCustomization().configuration(for: .capture))

        shown.moved(to: .bankAccount)

        XCTAssertEqual(shown.heldMethod(after: Self.unresolved, holding: nil), .bankAccount)
    }

    /// The service answered the retry, so the next charge is a payment of its own and may use any method.
    func testADeclineOrARefusalOfWhatWasSentEndsTheHold() throws {
        var shown = ShownFormMethod()
        shown.formBuilt(with: PayInFormCustomization().configuration(for: .capture, holding: .bankAccount))
        let body = Data(#"{"reason":"Declined"}"#.utf8)
        let answers: [Error] = try [
            PayabliPaymentError.decline(JSONDecoder().decode(PayabliDeclineError.self, from: body)),
            PayabliPaymentError.validation(JSONDecoder().decode(PayabliValidationError.self, from: body)),
            PayabliPayInError.Refused(failure: PayabliPayInFailure(code: "D0001", reason: "Declined", httpStatusCode: 402)),
            PayabliPayInError.ServiceError(failure: PayabliPayInFailure(reason: "Invalid amount", status: 400))
        ]

        for error in answers {
            let answer = PayInFailure(error, operation: .capture)
            XCTAssertNil(shown.heldMethod(after: answer, holding: .bankAccount), "\(error)")
        }
    }

    /// The service has not answered the payment the retry names, so it is still open.
    func testAFailureTheServiceDidNotAnswerKeepsTheHold() {
        var shown = ShownFormMethod()
        shown.formBuilt(with: PayInFormCustomization().configuration(for: .capture, holding: .bankAccount))
        let failures: [Error] = [
            Reason(type: .retryNotSamePayment),
            Reason(type: .serverError),
            Reason(type: .paymentReferenceOpen),
            PayabliPayInError.InvalidInput(field: "paymentDetails.totalAmount", reason: "amount"),
            PayabliPayInError.InvalidInput(field: nil, reason: "Card number failed validation."),
            PayabliPayInError.ServiceError(failure: PayabliPayInFailure(reason: "Unavailable", status: 503))
        ]

        for error in failures {
            let failure = PayInFailure(error, operation: .capture)
            XCTAssertEqual(shown.heldMethod(after: failure, holding: .bankAccount), .bankAccount, "\(error)")
        }
    }

    /// A save moves no money and sends no retry, so a held payment's method does not bind it.
    func testASaveWhileAPaymentsRetryIsOpenKeepsEveryMethod() {
        let save = PayInFormCustomization().configuration(for: .storedMethod, holding: .bankAccount)

        XCTAssertEqual(save.allowedMethods, [.card, .bankAccount])
        XCTAssertEqual(save.defaultMethod, .card)
    }

    private static let unresolved = PayInFailure(
        PayabliPayInError.Unsettled(cause: Reason(type: .networkError)),
        operation: .capture
    )
}

private struct Reason: PayabliError {
    let type: PayabliErrorType

    var reason: String {
        "refused"
    }

    var detail: String? {
        nil
    }
}

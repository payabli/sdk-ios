import XCTest

/// The S-Capture tab, walked through its presets. Nothing is submitted, so no token server is needed.
///
/// Each preset is attached as a screenshot, because what it changes is how the form looks.
final class FormCustomizationUITests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    func testTheTabIsAbsentUntilSwitchedOn() {
        let app = launch(showingSimpleCapture: false)

        XCTAssertTrue(app.tabBars.buttons["Config"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["S-Capture"].exists)
    }

    func testEachPresetRenders() {
        let app = launch(showingSimpleCapture: true)
        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()

        let cardNumber = app.textFields["payabli.payIn.field.cardNumber"]
        XCTAssertTrue(cardNumber.waitForExistence(timeout: 10), "the form never appeared")
        let firstName = app.textFields["payabli.payIn.field.firstName"]
        XCTAssertFalse(firstName.exists, "the Default preset shows a customer section the SDK's default has not")
        attachScreenshot("default-capture")

        choosePreset("Brand", in: app)
        XCTAssertTrue(firstName.waitForExistence(timeout: 10), "the Brand preset shows no customer section")
        XCTAssertTrue(app.buttons["Bank account"].exists, "the Brand preset offers no bank account")
        attachScreenshot("brand-capture")

        choosePreset("Minimal", in: app)
        XCTAssertFalse(app.buttons["Bank account"].exists, "the card-only preset still offers a bank account")
        attachScreenshot("minimal-capture")

        choosePreset("Brand", in: app)
        app.buttons["Tokenize"].tap()
        XCTAssertTrue(cardNumber.waitForExistence(timeout: 10))
        attachScreenshot("brand-tokenize")
    }

    func testAuthorizeIsOfferedOnceSwitchedOn() {
        let app = launch(showingSimpleCapture: true)
        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()
        XCTAssertTrue(app.textFields["payabli.payIn.field.cardNumber"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Authorize"].exists, "Authorize is offered before the setting is on")

        app.buttons["simpleCapture.menu"].tap()
        let offer = app.buttons["Offer Authorize"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5), "the menu has no Offer Authorize setting")
        offer.tap()
        if app.buttons["Offer Authorize"].exists {
            app.swipeDown()
        }

        let authorize = app.buttons["Authorize"]
        XCTAssertTrue(authorize.waitForExistence(timeout: 5), "Authorize is not offered once switched on")
        authorize.tap()
        XCTAssertTrue(app.textFields["payabli.payIn.field.cardNumber"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Bank account"].exists, "an authorization offers a bank account")
        app.swipeUp()
        app.swipeUp()
        attachScreenshot("default-authorize")
    }

    func testAnInvalidAmountTakesTheFormAway() {
        let app = launch(showingSimpleCapture: true)
        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()

        let cardNumber = app.textFields["payabli.payIn.field.cardNumber"]
        XCTAssertTrue(cardNumber.waitForExistence(timeout: 10), "the form never appeared")

        let amount = app.textFields["simpleCapture.amount"]
        // At the trailing edge the caret lands after the text, so each delete takes one character.
        amount.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let typed = (amount.value as? String) ?? ""
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count) + "0")
        XCTAssertEqual(amount.value as? String, "0")

        XCTAssertTrue(app.staticTexts["simpleCapture.amountError"].waitForExistence(timeout: 5))
        XCTAssertFalse(cardNumber.exists, "the form is still drawn over an amount of zero")

        amount.typeText("5")
        XCTAssertTrue(cardNumber.waitForExistence(timeout: 10), "the form did not return for a valid amount")
        XCTAssertFalse(app.staticTexts["simpleCapture.amountError"].exists)
    }

    private func launch(showingSimpleCapture: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PayabliEnvironment", "sandbox", "-showsSimpleCapture", showingSimpleCapture ? "YES" : "NO"]
        app.launch()
        return app
    }

    private func choosePreset(_ name: String, in app: XCUIApplication) {
        app.buttons["simpleCapture.menu"].tap()
        let item = app.buttons[name]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the \(name) preset is not in the menu")
        item.tap()
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

/// The S-Capture tab submitting for real, once per operation, under the Brand preset.
///
/// Skips unless `PAYABLI_QA_LIVE` is `1`, because these charge a paypoint. Takes `PAYABLI_QA_ENVIRONMENT`
/// and `PAYABLI_QA_TOKEN_HOST` the same way the walkthrough does.
final class FormCustomizationLiveUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PAYABLI_QA_LIVE"] == "1",
            "set TEST_RUNNER_PAYABLI_QA_LIVE=1 to submit against a real paypoint"
        )
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        app.launchArguments = [
            "-PayabliEnvironment", environment["PAYABLI_QA_ENVIRONMENT"] ?? "sandbox",
            "-showsSimpleCapture", "YES"
        ]
        if let tokenHost = environment["PAYABLI_QA_TOKEN_HOST"], !tokenHost.isEmpty {
            app.launchArguments += ["-PayabliTokenHost", tokenHost]
        }
        app.launch()

        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()
        app.buttons["simpleCapture.menu"].tap()
        app.buttons["Brand"].tap()
    }

    func testCapturingUnderTheBrandPreset() {
        fillAndSubmit("Pay now")
        expectResult(prefix: "Captured:")
    }

    func testAuthorizingUnderTheBrandPreset() {
        app.buttons["simpleCapture.menu"].tap()
        let offer = app.buttons["Offer Authorize"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5), "the menu has no Offer Authorize setting")
        offer.tap()
        if app.buttons["Offer Authorize"].exists {
            app.swipeDown()
        }
        let authorize = app.buttons["Authorize"]
        XCTAssertTrue(authorize.waitForExistence(timeout: 5), "Authorize is not offered once switched on")
        authorize.tap()
        fillAndSubmit("Place hold")
        expectResult(prefix: "Authorized:")
    }

    func testTokenizingUnderTheBrandPreset() {
        app.buttons["Tokenize"].tap()
        fillAndSubmit("Save for later")
        expectResult(prefix: "Payment method saved")
    }

    private func fillAndSubmit(_ submit: String) {
        let entries: [(String, String)] = [
            ("firstName", "Simple"),
            ("lastName", "Capture"),
            ("customerNumber", "SIMPLE-CAPTURE-IOS"),
            ("billingEmail", "simple-capture@example.com"),
            ("cardholderName", "Simple Capture"),
            ("cardNumber", "4242424242424242"),
            ("cardSecurityCode", "999"),
            ("cardPostalCode", "22039")
        ]
        let numberPadFields = ["cardNumber", "cardSecurityCode"]
        for (field, text) in entries {
            let identifier = "payabli.payIn.field.\(field)"
            let box = app.textFields[identifier]
            XCTAssertTrue(box.waitForExistence(timeout: 10), "the form has no \(field) box")
            box.tap()
            guard numberPadFields.contains(field) else {
                box.typeText(text)
                continue
            }
            // `typeText` drops the pad for a moment and brings it back, which moves Done away from the tap aimed at it.
            for digit in text {
                app.keyboards.keys[String(digit)].tap()
            }
            // The bar over the pad can cover the next box, which then never takes the tap.
            app.buttons["payabli.payIn.control.keyboardDone"].tap()
        }

        // The wheel opens on the current month, which is still a valid expiry, so accepting it is the whole choice.
        app.buttons["payabli.payIn.field.cardExpiration"].tap()
        let done = app.buttons["payabli.payIn.control.expirationDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the expiry picker never opened")
        done.tap()

        let button = app.buttons[submit]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(submit) button")
        if !button.isHittable {
            app.swipeUp()
        }
        button.tap()
    }

    private func expectResult(prefix: String) {
        let outcome = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        let failure = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Failed:")).firstMatch
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !outcome.exists, !failure.exists {
            _ = outcome.waitForExistence(timeout: 1)
        }
        XCTAssertFalse(failure.exists, failure.exists ? failure.label : "")
        XCTAssertTrue(outcome.exists, "no \(prefix) result within thirty seconds")

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = prefix
        shot.lifetime = .keepAlways
        add(shot)
    }
}

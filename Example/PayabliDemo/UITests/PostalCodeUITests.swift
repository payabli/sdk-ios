import XCTest

/// The postal code boxes on the S-Capture tab's form: four digits show "Enter 5 digits" and keep the submit button
/// disabled, and a fifth takes the message away and enables it. Nothing is submitted, so the test needs the sample app
/// built, with `Secrets.swift` and `SDK/ExtraEnvironments.swift` copied from their `.sample` files, and no token server
/// or working entry point.
final class PostalCodeUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    func testFourDigitsShowTheMessageAndKeepSubmitDisabledUntilTheFifth() {
        launch(showingBillingPostalCode: false)
        fillEverythingButThePostalCode()

        checkFourThenFiveDigits(in: "cardPostalCode")
    }

    func testABillingPostalCodeOfFourDigitsShowsTheMessageAndKeepsSubmitDisabledUntilTheFifth() {
        launch(showingBillingPostalCode: true)
        fillEverythingButThePostalCode()
        let cardPostalCode = app.textFields["payabli.payIn.field.cardPostalCode"]
        XCTAssertTrue(cardPostalCode.waitForExistence(timeout: 10), "the form has no postal code box")
        cardPostalCode.tap()
        cardPostalCode.typeText("12345")

        checkFourThenFiveDigits(in: "billingPostalCode")
    }

    private func launch(showingBillingPostalCode: Bool) {
        app.launchArguments = [
            "-PayabliEnvironment", "sandbox",
            "-showsSimpleCapture", "YES",
            "-showsBillingPostalCode", showingBillingPostalCode ? "YES" : "NO"
        ]
        app.launch()
        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()
    }

    private func checkFourThenFiveDigits(in field: String) {
        let postalCode = app.textFields["payabli.payIn.field.\(field)"]
        XCTAssertTrue(postalCode.waitForExistence(timeout: 10), "the form has no \(field) box")
        postalCode.tap()
        postalCode.typeText("1234")

        let message = app.staticTexts["Enter 5 digits"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), "four digits in \(field) show no message")
        let submit = app.buttons["Pay"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5), "no Pay button")
        XCTAssertTrue(wait(for: submit, isEnabled: false), "four digits in \(field) leave the submit button enabled")

        postalCode.typeText("5")

        XCTAssertTrue(message.waitForNonExistence(timeout: 5), "five digits in \(field) leave the message shown")
        XCTAssertTrue(wait(for: submit, isEnabled: true), "five digits in \(field) leave the submit button disabled")
    }

    /// Waits for a button to be drawn on or off, since the button redraws a moment after the field it follows.
    ///
    /// - Parameter button: the button read.
    /// - Parameter isEnabled: whether it is waited on to take a tap.
    /// - Returns: whether it was drawn so within five seconds.
    private func wait(for button: XCUIElement, isEnabled: Bool) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == %@", NSNumber(value: isEnabled))
        let drawn = XCTNSPredicateExpectation(predicate: predicate, object: button)
        return XCTWaiter().wait(for: [drawn], timeout: 5) == .completed
    }

    private func fillEverythingButThePostalCode() {
        let entries: [(String, String)] = [
            ("cardholderName", "Postal Code"),
            ("cardNumber", "4242424242424242"),
            ("cardSecurityCode", "999")
        ]
        for (field, text) in entries {
            let identifier = "payabli.payIn.field.\(field)"
            // The CVV is a secure field, so it is not among the text fields.
            let box = field == "cardSecurityCode" ? app.secureTextFields[identifier] : app.textFields[identifier]
            XCTAssertTrue(box.waitForExistence(timeout: 10), "the form has no \(field) box")
            box.tap()
            box.typeText(text)
        }

        // The wheel opens on the current month, which is still a valid expiry, so accepting it is the whole choice.
        app.buttons["payabli.payIn.field.cardExpiration"].tap()
        let done = app.buttons["payabli.payIn.control.expirationDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the expiry picker never opened")
        done.tap()
    }
}

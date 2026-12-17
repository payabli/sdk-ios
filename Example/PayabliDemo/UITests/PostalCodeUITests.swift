import XCTest

/// The card postal code on the S-Capture tab's form: four digits show "Enter 5 digits" and keep the submit button
/// disabled, and a fifth takes the message away and enables it. Nothing is submitted, so no token server is needed.
final class PostalCodeUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        app.launchArguments = ["-PayabliEnvironment", "sandbox", "-showsSimpleCapture", "YES"]
        app.launch()
        let tab = app.tabBars.buttons["S-Capture"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the S-Capture tab is not shown")
        tab.tap()
    }

    func testFourDigitsShowTheMessageAndKeepSubmitDisabledUntilTheFifth() {
        fillEverythingButThePostalCode()
        let postalCode = app.textFields["payabli.payIn.field.cardPostalCode"]
        XCTAssertTrue(postalCode.waitForExistence(timeout: 10), "the form has no postal code box")
        postalCode.tap()
        postalCode.typeText("1234")

        let message = app.staticTexts["Enter 5 digits"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), "four digits show no message")
        let submit = app.buttons["Pay"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5), "no Pay button")
        XCTAssertFalse(submit.isEnabled, "four digits leave the submit button enabled")

        postalCode.typeText("5")

        XCTAssertTrue(message.waitForNonExistence(timeout: 5), "five digits leave the message shown")
        XCTAssertTrue(submit.isEnabled, "five digits leave the submit button disabled")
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

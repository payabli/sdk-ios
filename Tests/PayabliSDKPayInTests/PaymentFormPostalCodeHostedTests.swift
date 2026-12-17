@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import SwiftUI
import UIKit
import XCTest

/// The postal code fields as the hosted form draws them: the keyboard they raise, what typing into them keeps, the
/// message under them, what a screen reader hears, and a row that keeps its height while the message comes and goes.
@MainActor
final class PaymentFormPostalCodeHostedTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    func testBothPostalCodeFieldsRaiseANumberPad() throws {
        let hosted = host()

        for field in [PayabliPayInField.cardPostalCode, .billingPostalCode] {
            let textField = try XCTUnwrap(hosted.textField(field), field.rawValue)
            XCTAssertEqual(textField.keyboardType, .numberPad, field.rawValue)
            XCTAssertNotNil(textField.inputAccessoryView, "\(field.rawValue) has no way back from its keyboard")
        }
    }

    func testTypingIntoAPostalCodeFieldKeepsTheFirstFiveAsciiDigits() throws {
        let hosted = host()
        let cases: [(start: String, at: Int, typed: String, kept: String)] = [
            ("", 0, "12345-6789", "12345"),
            ("", 0, "A1A 1A1", "111"),
            ("", 0, "１２３４５", ""),
            ("12345", 0, "6", "61234")
        ]
        for field in [PayabliPayInField.cardPostalCode, .billingPostalCode] {
            for testCase in cases {
                hosted.set(field, testCase.start)
                hosted.render { hosted.value(field) == testCase.start }
                let textField = try XCTUnwrap(hosted.textField(field), field.rawValue)

                _ = textField.delegate?.textField?(
                    textField,
                    shouldChangeCharactersIn: NSRange(location: testCase.at, length: 0),
                    replacementString: testCase.typed
                )
                textField.sendActions(for: .editingChanged)
                hosted.render { hosted.value(field) == testCase.kept }

                XCTAssertEqual(hosted.value(field), testCase.kept, "\(field.rawValue) \(testCase.typed)")
                XCTAssertEqual(textField.text?.count, testCase.kept.count, "\(field.rawValue) \(testCase.typed)")
            }
        }
    }

    func testTheFieldsHintCarriesTheMessageWhileItShows() throws {
        let hosted = host()
        for field in [PayabliPayInField.cardPostalCode, .billingPostalCode] {
            hosted.set(field, "1234")
            hosted.render { hosted.textField(field)?.accessibilityHint?.contains("Enter 5 digits") == true }
            XCTAssertTrue(
                try XCTUnwrap(hosted.textField(field)?.accessibilityHint).contains("Enter 5 digits"),
                field.rawValue
            )

            hosted.set(field, "12345")
            hosted.render { hosted.textField(field)?.accessibilityHint?.contains("Enter 5 digits") != true }
            XCTAssertFalse(hosted.textField(field)?.accessibilityHint?.contains("Enter 5 digits") ?? false, field.rawValue)
        }
    }

    func testTheMessageIsAnnouncedOnceWhenItAppears() {
        let hosted = host()
        let field = PayabliPayInField.cardPostalCode
        let expected = "Postal code: Enter 5 digits"

        for (value, announced) in [("1", 1), ("12", 1), ("123", 1), ("12345", 1), ("1234", 2)] {
            hosted.set(field, value)
            hosted.settle()
            XCTAssertEqual(hosted.announcements.filter { $0 == expected }.count, announced, value)
        }
        XCTAssertEqual(hosted.announcements.count, 2, "\(hosted.announcements)")
    }

    /// Read from where the form lays out the field drawn next, so a row that grows moves it down.
    func testAPostalCodeRowKeepsItsHeightWhileTheMessageComesAndGoes() throws {
        let hosted = host()
        let below: [(PayabliPayInField, PayabliPayInField)] = [
            (.cardPostalCode, .billingPostalCode), (.billingPostalCode, .firstName)
        ]
        for (field, next) in below {
            hosted.set(field, "")
            hosted.settle()
            let without = try XCTUnwrap(hosted.top(of: next), next.rawValue)

            hosted.set(field, "1234")
            hosted.render { hosted.viewModel.postalCodeValidationMessage(for: field) != nil }
            hosted.settle()
            let with = try XCTUnwrap(hosted.top(of: next), next.rawValue)

            XCTAssertEqual(with, without, accuracy: 0.5, "\(field.rawValue) moves the rows below it")
            hosted.set(field, "12345")
        }
    }

    func testTheSubmitHintSaysToEditAFieldThatShowsAMessage() {
        let hosted = host()
        hosted.viewModel.cardholderName = "Jane Doe"
        hosted.viewModel.cardNumber = "4111111111111111"
        hosted.viewModel.cardExpiration = "02/37"
        hosted.viewModel.cardCvv = "123"
        hosted.set(.cardPostalCode, "1234")
        hosted.settle()

        XCTAssertEqual(hosted.form.submitAccessibilityHint, "Edit the fields that were not accepted before submitting.")

        hosted.set(.cardPostalCode, "12345")
        hosted.settle()
        XCTAssertEqual(hosted.form.submitAccessibilityHint, "")
    }

    // MARK: - Support

    private func host() -> HostedPostalForm {
        let viewModel = PayabliPayInViewModel(
            component: PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: SendCountTransport()),
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(
                allowedMethods: [.card],
                cardFieldOrder: PayabliPayInFormConfiguration.defaultCardFieldOrder + [.billingPostalCode, .firstName]
            )
        )
        let hosted = HostedPostalForm(viewModel: viewModel)
        hosted.render { hosted.textField(.billingPostalCode) != nil && hosted.textField(.firstName) != nil }
        return hosted
    }
}

/// A card form showing both postal code fields, hosted in a scrolling window, with what it announces recorded.
@MainActor
private final class HostedPostalForm {
    let viewModel: PayabliPayInViewModel
    let form: PayabliPayInForm
    let host: UIHostingController<AnyView>
    private let recorder = AnnouncementRecorder()

    var announcements: [String] {
        recorder.messages
    }

    init(viewModel: PayabliPayInViewModel) {
        self.viewModel = viewModel
        var form = PayabliPayInForm(viewModel: viewModel, onCompleted: { _ in }, onFailed: { _ in }, onMethodChanged: { _ in })
        let recorder = recorder
        form.announce = { recorder.messages.append($0) }
        self.form = form
        // Top-aligned at its own height, as a host's scrolling screen draws it, so a row that grows moves what is below.
        host = PayInUIKitHostingSupport.host(AnyView(ScrollView { form }))
    }

    func textField(_ field: PayabliPayInField) -> UITextField? {
        host.view.payabliCoverageAllSubviews
            .compactMap { $0 as? UITextField }
            .first { $0.accessibilityIdentifier == PayabliPayInAccessibility.fieldIdentifier(field) }
    }

    func value(_ field: PayabliPayInField) -> String {
        field == .cardPostalCode ? viewModel.cardZip : viewModel.billingZip
    }

    /// Writes past the filter, as autofill or a host's own value could.
    func set(_ field: PayabliPayInField, _ value: String) {
        if field == .cardPostalCode {
            viewModel.cardZipStorage = value
        } else {
            viewModel.billingZipStorage = value
        }
    }

    func render(timeout: TimeInterval = 2, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    /// Several layout passes, so every change the last write caused has drawn and every `onChange` has run.
    func settle() {
        for _ in 0 ..< 6 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    /// Where the form lays out a field's box, in the hosting view's coordinates.
    func top(of field: PayabliPayInField) -> CGFloat? {
        textField(field).map { $0.convert($0.bounds, to: host.view).minY }
    }
}

@MainActor
private final class AnnouncementRecorder {
    var messages: [String] = []
}

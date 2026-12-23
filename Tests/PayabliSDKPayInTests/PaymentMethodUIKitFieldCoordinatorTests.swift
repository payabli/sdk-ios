@testable import PayabliSDKPayIn
import SwiftUI
import UIKit
import XCTest

/// Split from `PaymentMethodCoverageExpansionTests` rather than added to it: that class is already
/// at the `type_body_length` ceiling. These exercise `PayabliPayInUIKitTextField`'s
/// `Coordinator` directly against a bare `UITextField`, with no hosting controller — distinct from
/// the SwiftUI-hosted rendering tests that stayed behind.
final class PaymentMethodUIKitFieldCoordinatorTests: XCTestCase {
    /// The helper the update path calls, asserted directly: the framework propagates a container's
    /// disabled state to a wrapped view on current runtimes, so a hosted assertion cannot tell the
    /// representable's own application from the framework's.
    @MainActor
    func testUIKitFieldEnabledStateHelperRefusesInputAndDropsTheKeyboard() {
        let field = UITextField()
        field.frame = CGRect(x: 0, y: 0, width: 240, height: 44)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.addSubview(field)
        window.makeKeyAndVisible()

        PayabliPayInUIKitTextField.applyEnabledState(to: field, isEnabled: true)
        XCTAssertTrue(field.isEnabled)
        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertTrue(field.isFirstResponder)

        PayabliPayInUIKitTextField.applyEnabledState(to: field, isEnabled: false)

        XCTAssertFalse(field.isEnabled)
        XCTAssertFalse(field.isFirstResponder)
    }

    @MainActor
    func testUIKitTextFieldCoordinatorSanitizesAndTracksFocus() {
        var text = "12"
        var focusedField: PayabliPayInField?
        let field = PayabliPayInUIKitTextField(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "Card number",
            field: .cardNumber,
            focusedField: Binding(get: { focusedField }, set: { focusedField = $0 }),
            accessibilityLabel: "Card number",
            sanitize: \.digitsOnly
        )
        let coordinator = field.makeCoordinator()
        let textField = UITextField()
        textField.text = "12"

        coordinator.textFieldDidBeginEditing(textField)
        XCTAssertEqual(focusedField, .cardNumber)

        XCTAssertFalse(coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 2, length: 0),
            replacementString: "ab3"
        ))
        XCTAssertEqual(textField.text, "123")
        XCTAssertEqual(text, "123")

        XCTAssertTrue(coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 3, length: 0),
            replacementString: "4"
        ))

        coordinator.editingChanged(textField)
        XCTAssertEqual(text, "123")

        coordinator.textFieldDidEndEditing(textField)
        XCTAssertNil(focusedField)
    }

    private enum EditAction {
        case type(String)
        case backspace
        case forwardDelete
    }

    /// One edit: what the field holds with `|` at the cursor or around the selection, what the payer does, and what
    /// is left. An edit the field reformats leaves the cursor after the character it changed.
    private struct Edit {
        let name: String
        let spaced: Bool
        let before: String
        let action: EditAction
        let after: String
    }

    private static let edits: [Edit] = [
        Edit(name: "type at the end", spaced: true, before: "411|", action: .type("1"), after: "4111|"),
        Edit(name: "type past a group", spaced: true, before: "4111|", action: .type("2"), after: "4111 2|"),
        Edit(name: "type mid group", spaced: true, before: "4111 1|111 1", action: .type("9"), after: "4111 19|11 11"),
        Edit(name: "type before a space", spaced: true, before: "4111| 2222", action: .type("9"), after: "4111 9|222 2"),
        Edit(name: "type after a space", spaced: true, before: "4111 |2222", action: .type("9"), after: "4111 9|222 2"),
        Edit(name: "type a letter", spaced: true, before: "41|11 2", action: .type("a"), after: "41|11 2"),
        Edit(name: "type at the start", spaced: true, before: "|4111 2", action: .type("9"), after: "9|411 12"),
        Edit(name: "delete at the end", spaced: true, before: "4111 2|", action: .backspace, after: "4111|"),
        Edit(name: "delete mid group", spaced: true, before: "4123| 4567", action: .backspace, after: "412|4 567"),
        Edit(name: "delete after a space", spaced: true, before: "4123 |4567", action: .backspace, after: "412|4 567"),
        Edit(name: "delete a selection", spaced: true, before: "41|23 45|67", action: .backspace, after: "41|67"),
        Edit(name: "delete a selected space", spaced: true, before: "4123| |4567", action: .backspace, after: "4123| 567"),
        Edit(name: "delete forward at a space", spaced: true, before: "4123| 4567", action: .forwardDelete, after: "4123| 567"),
        Edit(name: "delete forward mid group", spaced: true, before: "41|23 4567", action: .forwardDelete, after: "41|34 567"),
        Edit(name: "delete forward to the last digit", spaced: true, before: "4123| 4", action: .forwardDelete, after: "4123|"),
        Edit(name: "paste a spaced number", spaced: true, before: "|", action: .type("4111-1111 2222"), after: "4111 1111 2222|"),
        Edit(name: "paste mid number", spaced: true, before: "41|11", action: .type("23 45"), after: "4123 45|11"),
        Edit(name: "paste over a selection", spaced: true, before: "4|111| 2222", action: .type("56"), after: "456|2 222"),
        Edit(
            name: "paste past the limit",
            spaced: true,
            before: "4111 1111 1111 1111 11|",
            action: .type("2345"),
            after: "4111 1111 1111 1111 112|"
        ),
        Edit(
            name: "type a repeated digit at the limit",
            spaced: true,
            before: "41|11 1111 1111 1111 111",
            action: .type("1"),
            after: "411|1 1111 1111 1111 111"
        ),
        Edit(name: "type mid number, no spaces", spaced: false, before: "41|11", action: .type("9"), after: "419|11"),
        Edit(name: "delete mid number, no spaces", spaced: false, before: "4123|4567", action: .backspace, after: "412|4567"),
        Edit(name: "paste with spaces, no spaces", spaced: false, before: "41|11", action: .type("2 3"), after: "4123|11")
    ]

    @MainActor
    func testEachEditLeavesTheCursorWhereThePayerWasEditing() {
        for edit in Self.edits {
            let viewModel = PayabliPayInViewModel(
                component: PayabliPayIn(
                    entryPoint: "entry",
                    environment: .sandbox,
                    transport: MockPaymentCaptureTransport(responseBody: "{}")
                ),
                operation: .storePaymentMethod(),
                configuration: PayabliPayInFormConfiguration(
                    formatting: PayabliPayInFormatting(insertsCardNumberSpaces: edit.spaced)
                )
            )
            let marks = edit.before.components(separatedBy: "|")
            var text = marks.joined()
            let coordinator = PayabliPayInUIKitTextField(
                text: Binding(get: { text }, set: { text = $0 }),
                placeholder: "",
                field: .cardNumber,
                focusedField: .constant(nil),
                accessibilityLabel: "Card number",
                sanitize: viewModel.formatCardNumber
            ).makeCoordinator()
            let textField = UITextField()
            textField.delegate = coordinator
            textField.addTarget(
                coordinator,
                action: #selector(PayabliPayInUIKitTextField.Coordinator.editingChanged(_:)),
                for: .editingChanged
            )
            textField.text = text
            let selected = marks.count == 3 ? marks[1].utf16.count : 0
            UIKitTyping.select(NSRange(location: marks[0].utf16.count, length: selected), in: textField)

            switch edit.action {
            case let .type(string):
                UIKitTyping.type(string, into: textField)
            case .backspace:
                UIKitTyping.backspace(in: textField)
            case .forwardDelete:
                UIKitTyping.forwardDelete(in: textField)
            }

            let cursor = UIKitTyping.selection(in: textField)
            XCTAssertEqual(cursor.length, 0, edit.name)
            let drawn = NSMutableString(string: textField.text ?? "")
            drawn.insert("|", at: cursor.location)
            XCTAssertEqual(drawn as String, edit.after, edit.name)
            XCTAssertEqual(text, textField.text, "\(edit.name): the form holds what is drawn")
        }
    }

    /// Text can change without the delegate being asked, so the field reads the cursor from the text it was given.
    @MainActor
    func testTextTheDelegateNeverSawIsFormattedAroundTheCursor() {
        typealias Coordinator = PayabliPayInUIKitTextField.Coordinator
        let events: [(name: String, send: (Coordinator, UITextField) -> Void)] = [
            ("editing changed", { $0.editingChanged($1) }),
            ("editing ended", { $0.textFieldDidEndEditing($1) })
        ]
        for event in events {
            let viewModel = PayabliPayInViewModel(
                component: PayabliPayIn(
                    entryPoint: "entry",
                    environment: .sandbox,
                    transport: MockPaymentCaptureTransport(responseBody: "{}")
                ),
                operation: .storePaymentMethod()
            )
            var text = ""
            let coordinator = PayabliPayInUIKitTextField(
                text: Binding(get: { text }, set: { text = $0 }),
                placeholder: "",
                field: .cardNumber,
                focusedField: .constant(nil),
                accessibilityLabel: "Card number",
                sanitize: viewModel.formatCardNumber
            ).makeCoordinator()
            let textField = UITextField()
            textField.text = "4111111111111111"
            UIKitTyping.select(NSRange(location: 6, length: 0), in: textField)

            event.send(coordinator, textField)

            XCTAssertEqual(textField.text, "4111 1111 1111 1111", event.name)
            XCTAssertEqual(UIKitTyping.selection(in: textField), NSRange(location: 7, length: 0), event.name)
            XCTAssertEqual(text, "4111 1111 1111 1111", event.name)
        }
    }

    @MainActor
    func testUIKitTextFieldDefaultSanitizerAllowsChangesAndRejectsInvalidRanges() {
        var text = "Hello"
        var focusedField: PayabliPayInField?
        let field = PayabliPayInUIKitTextField(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "",
            field: .cardholderName,
            focusedField: Binding(get: { focusedField }, set: { focusedField = $0 }),
            accessibilityLabel: "Cardholder name"
        )
        let coordinator = field.makeCoordinator()
        let textField = UITextField()
        textField.text = "Hello"

        XCTAssertFalse(coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 99, length: 0),
            replacementString: "!"
        ))
        XCTAssertTrue(coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 5, length: 0),
            replacementString: "!"
        ))

        coordinator.editingChanged(textField)
        XCTAssertEqual(text, "Hello")
    }
}

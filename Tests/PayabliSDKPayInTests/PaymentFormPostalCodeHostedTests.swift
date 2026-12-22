import Darwin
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
        let expectations: [(PayabliPayInField, String)] = [
            (.cardPostalCode, "Postal code: Enter 5 digits"),
            (.billingPostalCode, "Billing postal code: Enter 5 digits")
        ]
        for (field, expected) in expectations {
            let hosted = host()
            for (value, announced) in [("1", 1), ("12", 1), ("123", 1), ("12345", 1), ("1234", 2)] {
                hosted.set(field, value)
                hosted.render(timeout: 5) { hosted.announcements.filter { $0 == expected }.count == announced }
                // A short wait more, so an announcement made twice is counted.
                hosted.settle()
                XCTAssertEqual(hosted.announcements.filter { $0 == expected }.count, announced, "\(field.rawValue) \(value)")
            }
            XCTAssertEqual(hosted.announcements.count, 2, "\(field.rawValue) \(hosted.announcements)")
        }
    }

    /// Read from what the hosted form puts on screen, so a message the view model holds and the form does not draw
    /// reads as absent.
    func testTheFormDrawsTheMessageUnderAPostalCodeFieldOnlyWhileItHoldsSomethingOtherThanAZip() throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        let hosted = host()
        for field in [PayabliPayInField.cardPostalCode, .billingPostalCode] {
            for (value, drawn) in [("1234", true), ("12345", false), ("", false), ("1234", true), ("   ", false)] {
                hosted.set(field, value)
                hosted.render { (hosted.drawnMessage(for: field) == "Enter 5 digits") == drawn }
                hosted.settle()
                XCTAssertEqual(
                    hosted.drawnMessage(for: field),
                    drawn ? "Enter 5 digits" : nil,
                    "\(field.rawValue) \(value.debugDescription)"
                )
            }
        }
    }

    /// Read from where the form lays out the field drawn next, so a row that grows moves it down. Run with labels
    /// outside the fields, inside them, and with the field's own label hidden, since each draws the row differently.
    func testAFieldRowKeepsItsHeightWhileItsMessageComesAndGoesInEveryLabelLayout() throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        let below: [(PayabliPayInField, PayabliPayInField)] = [
            (.cardPostalCode, .billingPostalCode), (.billingPostalCode, .firstName)
        ]
        for (field, next) in below {
            let layouts: [(String, PayabliPayInLabelLayout, Set<PayabliPayInField>)] = [
                ("external labels", .external, []),
                ("labels inside the fields", .placeholder, []),
                ("its label hidden", .external, [field])
            ]
            for (layoutName, labelLayout, hiddenFieldLabels) in layouts {
                let name = "\(field.rawValue) with \(layoutName)"
                let hosted = host(labelLayout: labelLayout, hiddenFieldLabels: hiddenFieldLabels)
                hosted.showMessage(false, in: field)
                hosted.settle()
                XCTAssertNil(hosted.drawnMessage(for: field), name)
                let without = try XCTUnwrap(hosted.top(of: next), name)

                hosted.showMessage(true, in: field)
                hosted.render { hosted.drawnMessage(for: field) != nil }
                hosted.settle()
                XCTAssertNotNil(hosted.drawnMessage(for: field), "\(name) draws no message")
                let with = try XCTUnwrap(hosted.top(of: next), name)

                XCTAssertEqual(with, without, accuracy: 0.5, "\(name) moves the rows below it")
            }
        }
    }

    /// The card number row holds the space for "Invalid Card Number" only where its label is drawn outside the field:
    /// there the row keeps its height while the message comes and goes, and with labels inside the fields, or its own
    /// label hidden, the row holds no space and the message moves the field below it down. Read from where the form
    /// lays out the field drawn next.
    func testTheCardNumberRowHoldsItsMessageSpaceOnlyWhileItsLabelIsDrawnOutsideTheField() throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        let layouts: [(String, PayabliPayInLabelLayout, Set<PayabliPayInField>, holdsSpace: Bool)] = [
            ("external labels", .external, [], true),
            ("labels inside the fields", .placeholder, [], false),
            ("its label hidden", .external, [.cardNumber], false)
        ]
        let order: [PayabliPayInField] = [.cardNumber, .cardPostalCode, .cardholderName, .cardExpiration, .cardSecurityCode]
        for (name, labelLayout, hiddenFieldLabels, holdsSpace) in layouts {
            let hosted = host(labelLayout: labelLayout, hiddenFieldLabels: hiddenFieldLabels, cardFieldOrder: order)
            hosted.viewModel.cardNumber = "4111111111111111"
            hosted.render { hosted.textField(.cardNumber)?.text?.isEmpty == false }
            hosted.settle()
            XCTAssertNil(hosted.drawnMessage(for: .cardNumber), name)
            let without = try XCTUnwrap(hosted.top(of: .cardPostalCode), name)

            hosted.viewModel.cardNumber = "4111111111111112"
            hosted.render { hosted.drawnMessage(for: .cardNumber) != nil }
            hosted.settle()
            XCTAssertEqual(hosted.drawnMessage(for: .cardNumber), "Invalid Card Number", name)
            let with = try XCTUnwrap(hosted.top(of: .cardPostalCode), name)

            hosted.viewModel.cardNumber = "4111111111111111"
            hosted.render { hosted.drawnMessage(for: .cardNumber) == nil }
            hosted.settle()
            XCTAssertNil(hosted.drawnMessage(for: .cardNumber), name)
            XCTAssertEqual(try XCTUnwrap(hosted.top(of: .cardPostalCode), name), without, accuracy: 0.5, "\(name) after the message went")

            if holdsSpace {
                XCTAssertEqual(with, without, accuracy: 0.5, "\(name) moves the rows below it")
            } else {
                XCTAssertGreaterThan(with - without, 5, "\(name) holds space for a message it does not show")
            }
        }
    }

    /// Read from the submit button the hosted form draws, so a hint the form works out and does not put on the
    /// button reads as absent.
    func testTheSubmitHintSaysToEditAFieldThatShowsAMessage() throws {
        try HostedPostalForm.turnOnAccessibility(for: self)
        let hosted = host()
        hosted.viewModel.cardholderName = "Jane Doe"
        hosted.viewModel.cardNumber = "4111111111111111"
        hosted.viewModel.cardExpiration = "02/37"
        hosted.viewModel.cardCvv = "123"
        let editHint = "Edit the fields that were not accepted before submitting."

        hosted.set(.cardPostalCode, "1234")
        hosted.render { hosted.drawnSubmitButton?.accessibilityHint == editHint }
        XCTAssertEqual(try XCTUnwrap(hosted.drawnSubmitButton, "no submit button drawn").accessibilityHint, editHint)

        hosted.set(.cardPostalCode, "12345")
        hosted.render { hosted.drawnSubmitButton?.accessibilityHint?.isEmpty ?? true }
        hosted.settle()
        let drawn = try XCTUnwrap(hosted.drawnSubmitButton, "no submit button drawn")
        XCTAssertTrue(drawn.accessibilityHint?.isEmpty ?? true, drawn.accessibilityHint ?? "")
    }

    /// The switch the drawn-element tests turn on is put back as it was, whether it was on or off.
    func testTurningOnAccessibilityPutsTheSwitchBackAsItWas() throws {
        let accessibility = try ApplicationAccessibilitySwitch()
        let original = accessibility.isEnabled
        addTeardownBlock { accessibility.isEnabled = original }
        for earlier in [true, false, true] {
            accessibility.isEnabled = earlier
            var restores: [@Sendable () -> Void] = []
            try HostedPostalForm.turnOnAccessibility { restores.append($0) }
            XCTAssertTrue(accessibility.isEnabled, "not turned on from \(earlier)")
            XCTAssertEqual(restores.count, 1)
            restores.forEach { $0() }
            XCTAssertEqual(accessibility.isEnabled, earlier, "not put back as it was")
        }
    }

    /// The form the drawn-element tests call registers the restore on the test it is given: a test run on its own
    /// leaves the switch as it found it once that test ends, whether it was on or off.
    func testTurningOnAccessibilityForATestPutsTheSwitchBackWhenThatTestEnds() throws {
        let accessibility = try ApplicationAccessibilitySwitch()
        let original = accessibility.isEnabled
        addTeardownBlock { accessibility.isEnabled = original }
        for earlier in [true, false, true] {
            accessibility.isEnabled = earlier
            let probe = AccessibilityProbe(selector: #selector(AccessibilityProbe.turnOnAccessibility))
            // The case's own set-up, method and tear-down, teardown blocks included, without a run the runner would
            // report: a case started inside another stops the runner.
            probe.invokeTest()

            XCTAssertNil(probe.failure, "from \(earlier)")
            XCTAssertEqual(probe.sawItOn, true, "not turned on from \(earlier)")
            XCTAssertEqual(accessibility.isEnabled, earlier, "not put back as it was when the probe ended")
        }
    }

    // MARK: - Support

    private func host(
        labelLayout: PayabliPayInLabelLayout = .external,
        hiddenFieldLabels: Set<PayabliPayInField> = [],
        cardFieldOrder: [PayabliPayInField] = PayabliPayInFormConfiguration.defaultCardFieldOrder + [.billingPostalCode, .firstName]
    ) -> HostedPostalForm {
        let viewModel = PayabliPayInViewModel(
            component: PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: SendCountTransport()),
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(
                allowedMethods: [.card],
                cardFieldOrder: cardFieldOrder,
                labelLayout: labelLayout,
                hiddenFieldLabels: hiddenFieldLabels
            )
        )
        let hosted = HostedPostalForm(viewModel: viewModel)
        // The expiry is a button, not a text field.
        hosted.render { cardFieldOrder.filter { $0 != .cardExpiration }.allSatisfy { hosted.textField($0) != nil } }
        return hosted
    }
}

/// A test case invoked by hand from another test, never found by the runner: its one method is not named `test…`.
@MainActor
final class AccessibilityProbe: XCTestCase {
    private(set) var sawItOn: Bool?
    /// Kept rather than recorded, since a case run without a run has nowhere to record a failure.
    private(set) var failure: (any Error)?

    /// Turns the switch on for this case, as a drawn-element test does, and reads it.
    @objc func turnOnAccessibility() {
        do {
            try HostedPostalForm.turnOnAccessibility(for: self)
            sawItOn = try ApplicationAccessibilitySwitch().isEnabled
        } catch {
            failure = error
        }
    }
}

/// A payment form hosted top-aligned in a window, with what it announces recorded.
@MainActor
final class HostedPostalForm {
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
        // Not in a scroll view, whose content the accessibility tree leaves out in a hosted test.
        host = PayInUIKitHostingSupport.host(AnyView(VStack(spacing: 0) {
            form.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }))
    }

    func textField(_ field: PayabliPayInField) -> UITextField? {
        host.view.payabliCoverageAllSubviews
            .compactMap { $0 as? UITextField }
            .first { $0.accessibilityIdentifier == PayabliPayInAccessibility.fieldIdentifier(field) }
    }

    func value(_ field: PayabliPayInField) -> String {
        field == .cardPostalCode ? viewModel.cardZip : viewModel.billingZip
    }

    /// Writes the stored value past the filter, which no production path does: the form writes a postal code only
    /// through the filter, or clears it. A test uses it to put a value in place without typing it, and the drawn
    /// field then filters it as it would anything else.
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

    /// Puts a value in a postal code field that makes it draw its message, or one that draws none.
    func showMessage(_ shows: Bool, in field: PayabliPayInField) {
        set(field, shows ? "1234" : "")
    }

    /// Turns the app's accessibility on for one test, as an assistive technology would, so SwiftUI builds the
    /// accessibility elements `drawnMessage(for:)` and `drawnSubmitButton` read. Test code only: the switch is a
    /// private function of the system's accessibility library, which a simulator test has no other way to reach.
    /// The value it held before is put back when the test ends, whether it passed or failed.
    ///
    /// - Parameter test: the test that reads the drawn elements.
    /// - Throws: `XCTSkip` when the library or either function is missing from this system.
    static func turnOnAccessibility(for test: XCTestCase) throws {
        try turnOnAccessibility { test.addTeardownBlock($0) }
    }

    /// Turns the app's accessibility on, and hands over the block that puts back the value it held before.
    ///
    /// - Parameter restoringWith: takes the block that puts the earlier value back, to run when the test ends.
    /// - Throws: `XCTSkip` when the library or either function is missing from this system.
    static func turnOnAccessibility(restoringWith keep: (@escaping @Sendable () -> Void) -> Void) throws {
        let accessibility = try ApplicationAccessibilitySwitch()
        let earlier = accessibility.isEnabled
        keep { accessibility.isEnabled = earlier }
        accessibility.isEnabled = true
    }

    /// The submit button the form draws, read from the hosted view's accessibility elements.
    var drawnSubmitButton: NSObject? {
        Self.accessibilityElements(in: host.view).first {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == form.submitButtonText
        }
    }

    /// Whether the drawn submit button takes a tap, or nil when none is drawn.
    var drawnSubmitIsEnabled: Bool? {
        drawnSubmitButton.map { !$0.accessibilityTraits.contains(.notEnabled) }
    }

    /// Types into the drawn field as a payer would: the field's delegate takes the change, then the field reports it.
    ///
    /// - Parameter typed: the text typed.
    /// - Parameter field: the field typed into.
    /// - Parameter range: the drawn text it replaces; nil replaces all of it.
    /// - Returns: whether the field is drawn.
    @discardableResult
    func type(_ typed: String, into field: PayabliPayInField, replacing range: NSRange? = nil) -> Bool {
        guard let textField = textField(field) else { return false }
        let all = NSRange(location: 0, length: (textField.text ?? "").utf16.count)
        _ = textField.delegate?.textField?(textField, shouldChangeCharactersIn: range ?? all, replacementString: typed)
        textField.sendActions(for: .editingChanged)
        return true
    }

    /// Takes the hosting window off screen and lets it go, for a test that hosts many forms in turn.
    func close() {
        PayInUIKitHostingSupport.release(host)
    }

    /// The message the form draws under a field, read from the hosted view's accessibility elements, which leave out
    /// the hidden copy that holds the message's space.
    func drawnMessage(for field: PayabliPayInField) -> String? {
        let label = "\(PayabliPayInFormLabels().label(for: field)) error"
        return Self.accessibilityElements(in: host.view)
            .first { $0.accessibilityLabel == label }?
            .accessibilityValue
    }

    private static func accessibilityElements(in root: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 40 else { return [] }
        var children: [NSObject] = []
        if let elements = root.accessibilityElements as? [NSObject] {
            children = elements
        } else {
            let count = root.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                children = (0 ..< count).compactMap { root.accessibilityElement(at: $0) as? NSObject }
            }
        }
        if let view = root as? UIView {
            children += view.subviews
        }
        return children + children.flatMap { accessibilityElements(in: $0, depth: depth + 1) }
    }

    /// Where the form lays out a field's box, in the hosting view's coordinates.
    func top(of field: PayabliPayInField) -> CGFloat? {
        textField(field).map { $0.convert($0.bounds, to: host.view).minY }
    }
}

/// The app's accessibility switch, a private function pair of the system's accessibility library. Test code only.
struct ApplicationAccessibilitySwitch: @unchecked Sendable {
    private typealias IsEnabled = @convention(c) () -> Bool
    private typealias SetEnabled = @convention(c) (Bool) -> Void
    private let read: IsEnabled
    private let write: SetEnabled

    /// Finds the switch.
    ///
    /// - Throws: `XCTSkip` when the library or either function is missing from this system.
    init() throws {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW) else {
            throw XCTSkip("libAccessibility is not on this system, so the drawn accessibility elements cannot be read")
        }
        guard let readSymbol = dlsym(library, "_AXSApplicationAccessibilityEnabled"),
              let setSymbol = dlsym(library, "_AXSApplicationAccessibilitySetEnabled")
        else {
            throw XCTSkip("libAccessibility has no application accessibility switch on this system")
        }
        read = unsafeBitCast(readSymbol, to: IsEnabled.self)
        write = unsafeBitCast(setSymbol, to: SetEnabled.self)
    }

    var isEnabled: Bool {
        get { read() }
        nonmutating set { write(newValue) }
    }
}

@MainActor
private final class AnnouncementRecorder {
    var messages: [String] = []
}

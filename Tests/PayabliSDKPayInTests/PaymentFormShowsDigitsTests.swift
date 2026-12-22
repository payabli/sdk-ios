import OSLog
@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import PayabliSDKTestUtils
import SwiftUI
import UIKit
import XCTest

/// Every field the payer types into draws and reads out what was typed, and that text goes nowhere else.
@MainActor
final class PaymentFormShowsDigitsTests: PayInFormLeaseTestCase {
    private struct Entry {
        let field: PayabliPayInField
        let typed: String
        let drawn: String
        let contentType: UITextContentType?

        init(_ field: PayabliPayInField, _ typed: String, drawn: String? = nil, contentType: UITextContentType? = nil) {
            self.field = field
            self.typed = typed
            self.drawn = drawn ?? typed
            self.contentType = contentType
        }
    }

    private static let customer: [Entry] = [
        Entry(.firstName, "Jane2", contentType: .givenName),
        Entry(.lastName, "Doe3", contentType: .familyName),
        Entry(.customerNumber, "C-1009"),
        Entry(.billingEmail, "jane44@example.com", contentType: .emailAddress),
        Entry(.billingPostalCode, "33140")
    ]

    private static let card: [Entry] = [
        Entry(.cardholderName, "Jane Doe 5", contentType: .name),
        Entry(.cardNumber, "4111111111111111", drawn: "4111 1111 1111 1111", contentType: .creditCardNumber),
        Entry(.cardSecurityCode, "987"),
        Entry(.cardPostalCode, "33139")
    ]

    private static let bank: [Entry] = [
        Entry(.accountHolder, "Jane Doe 6", contentType: .name),
        Entry(.routingNumber, "123456780"),
        Entry(.accountNumber, "9876543210123")
    ]

    func testEveryTypedFieldDrawsAndReadsOutWhatWasTyped() throws {
        for (method, entries) in [(PayabliPayInMethodType.card, Self.card), (.bankAccount, Self.bank)] {
            let fields = try hostedFields(method, entries + Self.customer)
            XCTAssertEqual(fields.count, entries.count + Self.customer.count, "a typed field has no row in this table")

            for entry in entries + Self.customer {
                let textField = try XCTUnwrap(fields[entry.field], entry.field.rawValue)
                XCTAssertEqual(textField.accessibilityValue, "Empty", entry.field.rawValue)

                UIKitTyping.type(entry.typed, into: textField)
                settle()

                XCTAssertEqual(textField.text, entry.drawn, entry.field.rawValue)
                XCTAssertFalse(textField.isSecureTextEntry, entry.field.rawValue)
                XCTAssertEqual(
                    textField.accessibilityLabel,
                    PayabliPayInFormLabels.defaultFieldLabels[entry.field],
                    entry.field.rawValue
                )
                XCTAssertEqual(textField.accessibilityValue, entry.drawn, entry.field.rawValue)
                XCTAssertEqual(textField.textContentType, entry.contentType, entry.field.rawValue)
            }
        }
    }

    func testAValueTheFormAlreadyHoldsIsDrawnAndReadOut() throws {
        for (method, entries) in [(PayabliPayInMethodType.card, Self.card), (.bankAccount, Self.bank)] {
            let viewModel = PayabliPayInViewModel(
                component: flow(MockPaymentCaptureTransport(responseBody: "{}")),
                operation: .storePaymentMethod(),
                configuration: configuration(method, entries)
            )
            viewModel.cardNumber = "4111111111111111"
            viewModel.cardCvv = "987"
            viewModel.routingNumber = "123456780"
            viewModel.accountNumber = "9876543210123"
            let host = PayInUIKitHostingSupport.host(form(viewModel, LeaseCallbacks()))
            let fields = textFields(in: host.view, for: entries)

            let held: Set<PayabliPayInField> = [.cardNumber, .cardSecurityCode, .routingNumber, .accountNumber]
            for entry in entries where held.contains(entry.field) {
                let textField = try XCTUnwrap(fields[entry.field], entry.field.rawValue)
                XCTAssertEqual(textField.text, entry.drawn, entry.field.rawValue)
                XCTAssertEqual(textField.accessibilityValue, entry.drawn, entry.field.rawValue)
            }
        }
    }

    func testNothingTypedReachesALogRecordOrATelemetryEvent() async throws {
        let start = Date()
        for (method, entries) in [(PayabliPayInMethodType.card, Self.card), (.bankAccount, Self.bank)] {
            let payIn = flow(MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody))
            let viewModel = PayabliPayInViewModel(
                component: payIn,
                operation: .capture(PayabliPayInRequestConfiguration(
                    paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
                )),
                configuration: configuration(method, entries + Self.customer)
            )
            let host = PayInUIKitHostingSupport.host(form(viewModel, LeaseCallbacks()))
            let fields = textFields(in: host.view, for: entries + Self.customer)
            for entry in entries + Self.customer {
                try UIKitTyping.type(entry.typed, into: XCTUnwrap(fields[entry.field], entry.field.rawValue))
            }
            viewModel.cardExpiration = "02/30"
            _ = try await viewModel.submit()

            let completed = try await events(named: "payin.capture.completed")
            XCTAssertEqual(completed.count, 1, "the submission never completed")
            let sent = await recorder.drainBatches().joined()
            for value in typedValues(entries) {
                for event in sent {
                    XCTAssertFalse("\(event)".contains(value), "\(event.event) carries a typed value")
                }
            }
            for event in sent {
                // A duration can be any number of milliseconds, the security code's digits included.
                for (key, value) in event.properties where key != TelemetryProperty.durationMs.rawValue {
                    XCTAssertFalse(carriesSecurityCode(value), "\(event.event) carries the security code in \(key)")
                }
            }
        }

        PayabliLogger(category: .core).error("typed values are looked for in the records up to this one")
        let records = try OSLogStore(scope: .currentProcessIdentifier)
            .getEntries(matching: NSPredicate(format: "subsystem == %@", PayabliLogger.subsystem))
            .filter { $0.date >= start }
            .map(\.composedMessage)
        XCTAssertTrue(
            records.contains { $0.hasPrefix("typed values are looked for") },
            "the log could not be read, so it proves nothing"
        )
        for value in typedValues(Self.card + Self.bank) {
            XCTAssertFalse(records.contains { $0.contains(value) }, "a log record carries a typed value")
        }
        XCTAssertFalse(records.contains(where: carriesSecurityCode), "a log record carries the security code")
    }

    /// Whether `text` holds the typed security code on its own, not as part of a longer number or an identifier.
    private func carriesSecurityCode(_ text: String) -> Bool {
        text.range(of: "(?<![0-9A-Za-z])987(?![0-9A-Za-z])", options: .regularExpression) != nil
    }

    private func typedValues(_ entries: [Entry]) -> Set<String> {
        // The security code is short enough to turn up inside a timestamp or an identifier: `carriesSecurityCode`.
        let entries = (entries + Self.customer).filter { $0.field != .cardSecurityCode }
        return Set(entries.flatMap { [$0.typed, $0.drawn] })
    }

    private func configuration(_ method: PayabliPayInMethodType, _ entries: [Entry]) -> PayabliPayInFormConfiguration {
        let sections = [PayabliPayInFieldSection(fields: entries.map(\.field))]
        return PayabliPayInFormConfiguration(
            allowedMethods: [method],
            defaultMethod: method,
            cardSections: sections,
            bankSections: sections
        )
    }

    private func hostedFields(
        _ method: PayabliPayInMethodType,
        _ entries: [Entry]
    ) throws -> [PayabliPayInField: UITextField] {
        let host = PayInUIKitHostingSupport.host(PayabliPayInForm(
            payIn: flow(MockPaymentCaptureTransport(responseBody: "{}")),
            operation: .storePaymentMethod(),
            configuration: configuration(method, entries),
            onCompleted: { _ in },
            onFailed: { _ in },
            onMethodChanged: { _ in }
        ))
        return textFields(in: host.view, for: entries)
    }

    /// The form's text fields by the field each draws. One the table does not name fails the test.
    private func textFields(in view: UIView, for entries: [Entry]) -> [PayabliPayInField: UITextField] {
        PayInUIKitHostingSupport.waitForRenderedSubviews(in: view)
        let byIdentifier = Dictionary(uniqueKeysWithValues: entries.map {
            (PayabliPayInAccessibility.fieldIdentifier($0.field), $0.field)
        })
        var found: [PayabliPayInField: UITextField] = [:]
        for textField in view.payabliCoverageAllSubviews.compactMap({ $0 as? UITextField }) {
            guard let field = byIdentifier[textField.accessibilityIdentifier ?? ""] else {
                XCTFail("\(textField.accessibilityIdentifier ?? "a field") is not in the table")
                continue
            }
            found[field] = textField
        }
        return found
    }
}

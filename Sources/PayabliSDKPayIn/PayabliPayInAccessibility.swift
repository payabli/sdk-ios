import CoreGraphics

enum PayabliPayInAccessibility {
    static let minimumTouchTarget: CGFloat = 44

    static func fieldIdentifier(_ field: PayabliPayInField) -> String {
        "payabli.payIn.field.\(field.rawValue)"
    }

    /// The summary's Total row, which is no field.
    static let totalIdentifier = "payabli.payIn.summary.total"

    /// The control that accepts the expiry wheel. Every field in that view can be
    /// addressed by identifier and this button could only be found by its title,
    /// which is a visible string and the one thing a caller should not depend on.
    static let expirationDoneIdentifier = "payabli.payIn.control.expirationDone"

    /// The button on the accessory a keyboard with no return key carries. It shows
    /// a checkmark, so an identifier is the only way to address it.
    static let keyboardDoneIdentifier = "payabli.payIn.control.keyboardDone"

    /// What the checkmark is called, since a glyph carries no name of its own.
    static let keyboardDoneLabel = "Done"

    static func textFieldValue(
        text: String,
        isSecure: Bool
    ) -> String {
        let value = text.trimmed
        guard !value.isEmpty else { return "Empty" }
        return isSecure ? "Entered" : value
    }

    static func expirationValue(
        displayText: String,
        hasSelectedExpiration: Bool
    ) -> String {
        hasSelectedExpiration ? displayText : "No expiration selected"
    }

    static func expirationHint(format: String) -> String {
        "Opens month and year picker. Expected format \(format)."
    }

    static func pickerHint(label: String) -> String {
        "Opens \(label.lowercased()) options."
    }

    /// Empty while the button can submit, since its label names the action. Otherwise it says what is missing.
    ///
    /// - Parameter canSubmit: whether the form would send the submission now.
    /// - Parameter hasMarkedField: whether a refusal has a field marked on screen.
    /// - Parameter showsFieldMessage: whether a field on screen shows a message about what it holds.
    /// - Returns: the hint, empty while the button can submit.
    static func submitHint(
        canSubmit: Bool,
        hasMarkedField: Bool,
        showsFieldMessage: Bool
    ) -> String {
        if canSubmit {
            return ""
        }
        return hasMarkedField || showsFieldMessage
            ? "Edit the fields that were not accepted before submitting."
            : "Complete required fields before submitting."
    }

    static func submitValue(
        canSubmit: Bool,
        isSubmitting: Bool
    ) -> String {
        if isSubmitting {
            return "In progress"
        }
        return canSubmit ? "" : "Disabled"
    }

    static func cardNumberHint(
        brand: PayabliPayInCardBrand,
        validationMessage: String?
    ) -> String? {
        var parts: [String] = []
        if brand != .unknown {
            parts.append("\(brand.displayName) detected.")
        }
        if let validationMessage {
            parts.append("Error: \(validationMessage).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// A field's hint while it shows a message about what it holds.
    ///
    /// - Parameter message: the message the field shows, nil for none.
    /// - Returns: the hint, or nil when the field shows no message.
    static func fieldMessageHint(_ message: String?) -> String? {
        message.map { "Error: \($0)." }
    }

    static func errorLabel(_ message: String) -> String {
        "Error: \(message)"
    }

    static func fieldErrorLabel(
        fieldLabel: String,
        message: String
    ) -> String {
        "Error in \(fieldLabel): \(message)"
    }

    static func errorAnnouncement(for message: String?) -> String? {
        guard let message = message?.trimmed.nilIfEmpty else { return nil }
        return errorLabel(message)
    }

    static func fieldErrorAnnouncement(
        fieldLabel: String,
        message: String?
    ) -> String? {
        guard let message = message?.trimmed.nilIfEmpty else { return nil }
        return fieldErrorLabel(fieldLabel: fieldLabel, message: message)
    }

    /// The text of a field's mark when the service refused what was entered in it.
    static let rejectedFieldMessage = "That was not accepted"

    /// What a screen reader hears when a refusal marks fields.
    ///
    /// - Parameters:
    ///   - newlyMarked: The fields this refusal marked and the previous one did not.
    ///   - drawnFields: The fields the form draws, in the order it draws them.
    ///   - label: The label the form gives a field.
    ///   - message: The mark's own text.
    /// - Returns: One sentence per newly marked field the form draws, in its order, or `nil` when there is none.
    static func rejectedFieldsAnnouncement(
        newlyMarked: Set<PayabliPayInField>,
        drawnFields: [PayabliPayInField],
        label: (PayabliPayInField) -> String,
        message: String
    ) -> String? {
        let announced = drawnFields.filter(newlyMarked.contains).map { "\(label($0)): \(message)" }
        return announced.isEmpty ? nil : announced.joined(separator: ". ")
    }
}

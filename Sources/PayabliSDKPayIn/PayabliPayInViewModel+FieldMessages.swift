extension PayabliPayInViewModel {
    /// The message under a shown postal code field holding something that is not a five-digit ZIP.
    ///
    /// - Parameter field: the card or billing postal code field.
    /// - Returns: "Enter 5 digits", or nil for any other field, a hidden one, a blank one or a ZIP.
    func postalCodeValidationMessage(for field: PayabliPayInField) -> String? {
        let value: String
        switch field {
        case .cardPostalCode:
            value = cardZip
        case .billingPostalCode:
            value = billingZip
        default:
            return nil
        }
        let trimmed = value.payabliCaptureTrimmed
        guard activeFields.contains(field), !trimmed.isEmpty, !trimmed.payabliIsUSZip else { return nil }
        return Self.postalCodeMessage
    }

    static let postalCodeMessage = "Enter 5 digits"

    /// The postal code fields on screen that show their message, in the order the form draws them.
    var postalCodeFieldsWithMessage: [PayabliPayInField] {
        activeFields.filter { postalCodeValidationMessage(for: $0) != nil }
    }

    /// The message a field draws under itself for what it holds, apart from a refusal's mark.
    ///
    /// - Parameter field: the field drawn.
    /// - Returns: the message, or nil when the field shows none.
    func fieldMessage(for field: PayabliPayInField) -> String? {
        switch field {
        case .cardNumber:
            cardNumberValidationMessage
        case .cardPostalCode, .billingPostalCode:
            postalCodeValidationMessage(for: field)
        default:
            nil
        }
    }

    /// Whether a field on screen shows a message about what it holds.
    var hasFieldMessageOnScreen: Bool {
        activeFields.contains { fieldMessage(for: $0) != nil }
    }
}

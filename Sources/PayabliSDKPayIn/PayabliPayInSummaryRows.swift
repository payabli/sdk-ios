import Foundation
import PayabliSDKCore

/// The rows the payment summary draws, read one at a time by a host that draws its own summary.
public enum PayabliPayInSummaryRows {
    public static func labelText(
        for field: PayabliPayInField,
        labels: PayabliPayInFormLabels
    ) -> String {
        labels.label(for: field)
    }

    public static func totalLabelText(labels: PayabliPayInFormLabels) -> String {
        PayabliPayInFormLabels.nonBlank(labels.total) ?? "Total"
    }

    /// The figure a money row shows, at the two places it is sent, or nil when the form draws no row for it.
    ///
    /// The service fee and the surcharge are the figures supplied. Every other field, Amount included, has none, and
    /// every row is nil while submit would refuse the payment details.
    ///
    /// - Parameter field: the money field whose figure the row shows; any other field draws no row.
    /// - Parameter paymentDetails: the payment's amounts, at the precision the request carries them.
    /// - Returns: the figure the row shows, or nil when there is none to show.
    public static func rowAmount(for field: PayabliPayInField, paymentDetails: PayabliPayInPaymentDetails?) -> Decimal? {
        guard let paymentDetails, areValid(paymentDetails) else { return nil }
        switch field {
        case .serviceFee:
            return PayInAmount.shown(paymentDetails.serviceFee)
        case .surchargeFee:
            return PayInAmount.shown(paymentDetails.surchargeFee)
        default:
            return nil
        }
    }

    /// What the service charges, the total amount, which already holds any surcharge sent, or nil when submit would
    /// refuse the payment details.
    ///
    /// - Parameter paymentDetails: the payment's amounts, from which the charge is read.
    /// - Returns: the charge the Total row shows, or nil when there is none.
    public static func totalRowAmount(paymentDetails: PayabliPayInPaymentDetails?) -> Decimal? {
        guard let paymentDetails, areValid(paymentDetails) else { return nil }
        return PayInAmount.shown(paymentDetails.totalAmount)
    }

    /// A figure as the form writes it: the device locale's separators, the currency's symbol, two places.
    ///
    /// - Parameter amount: the figure to write, rounded here to the wire's two places.
    /// - Parameter currency: the charge's currency, which names the symbol; nil is drawn as USD, the currency an omitted
    ///   one is sent in.
    /// - Returns: the figure as text, in the device locale's separators.
    public static func formattedAmount(_ amount: Decimal, currency: PayabliCurrency?) -> String {
        formattedAmount(amount, currency: currency, locale: .current)
    }

    static func formattedAmount(_ amount: Decimal, currency: PayabliCurrency?, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currency.asSent.code
        // The two places the wire carries, whatever the currency's own convention, so the text is the figure sent.
        formatter.minimumFractionDigits = PayInAmount.wireFractionDigits
        formatter.maximumFractionDigits = PayInAmount.wireFractionDigits
        formatter.roundingMode = .halfUp
        let sent = PayInAmount.atWireScale(amount)
        return formatter.string(from: NSDecimalNumber(decimal: sent)) ?? "\(sent)"
    }

    private static func areValid(_ paymentDetails: PayabliPayInPaymentDetails) -> Bool {
        (try? paymentDetails.validate()) != nil
    }
}

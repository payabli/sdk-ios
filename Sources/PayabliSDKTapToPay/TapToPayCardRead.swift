import Foundation

// MARK: - Card read request / result

/// Parameters the facade hands to the provider for an NFC charge. Atomic
/// providers (Fiserv) forward the merchant IDs to their processor SDK so the
/// charge can be correlated with the Payabli `paymentTransId`.
package struct CardReadRequest: Sendable {
    package let amount: Decimal
    /// Payabli-generated `paymentTransId` from `/initiate`. Sent to the
    /// processor SDK as its primary merchant-side correlation identifier.
    package let merchantTransactionId: String
    /// The same id as a record may show it, or nil when the caller holds none.
    package let loggedTransactionId: TransactionId?
    package let merchantOrderId: String?
    package let merchantInvoiceNumber: String?
    /// Structured customer data as provided to `PayabliTTP.charge(..., customer:)`.
    /// Never `nil` — an empty `PayabliTTPCustomerData` is passed when the host
    /// app did not supply customer information, so adapters can always rely on
    /// a concrete value type.
    package let customer: PayabliTTPCustomerData
    /// Structured invoice data as provided to `PayabliTTP.charge(..., invoice:)`.
    package let invoice: PayabliTTPInvoiceData

    package init(
        amount: Decimal,
        merchantTransactionId: String,
        loggedTransactionId: TransactionId? = nil,
        merchantOrderId: String? = nil,
        merchantInvoiceNumber: String? = nil,
        customer: PayabliTTPCustomerData = PayabliTTPCustomerData(),
        invoice: PayabliTTPInvoiceData = PayabliTTPInvoiceData()
    ) {
        self.amount = amount
        self.merchantTransactionId = merchantTransactionId
        self.loggedTransactionId = loggedTransactionId
        self.merchantOrderId = merchantOrderId
        self.merchantInvoiceNumber = merchantInvoiceNumber
        self.customer = customer
        self.invoice = invoice
    }
}

/// Provider-agnostic encrypted card-read result.
package struct CardReadResult: Sendable {
    /// Provider identifier — see `TapToPayProvider.providerId`.
    package let provider: String

    /// Encrypted payload the backend forwards to the processor. Used by
    /// providers that follow a "collect then charge" flow. For atomic providers
    /// (Fiserv) this is empty and the full response lives in
    /// `providerResponseJSON`.
    package let encryptedPayload: Data

    /// Detected card network, when the provider can surface it.
    package let cardNetwork: String?

    /// Additional provider-specific string metadata (forwarded as-is to the API).
    package let providerMetadata: [String: String]

    /// Full provider charge response, encoded as JSON. Forwarded verbatim to
    /// `PATCH /api/v2/MoneyIn/update/{id}` under the `fiservResponse` key.
    /// `nil` when the provider does not return a processor response at the SDK
    /// layer (payload-only providers).
    package let providerResponseJSON: Data?

    /// What the processor answered for this sale. A provider that does not say is `indeterminate`.
    package let outcome: CardReadOutcome

    /// The processor's own word for the sale's state, kept for diagnosis and never shown to a host.
    package let providerState: String?

    package init(
        provider: String,
        encryptedPayload: Data,
        cardNetwork: String? = nil,
        providerMetadata: [String: String] = [:],
        providerResponseJSON: Data? = nil,
        outcome: CardReadOutcome = .indeterminate,
        providerState: String? = nil
    ) {
        self.provider = provider
        self.encryptedPayload = encryptedPayload
        self.cardNetwork = cardNetwork
        self.providerMetadata = providerMetadata
        self.providerResponseJSON = providerResponseJSON
        self.outcome = outcome
        self.providerState = providerState
    }
}

/// Whether the processor took the sale, refused it, or answered neither.
package enum CardReadOutcome: Sendable, Equatable {
    case approved
    case declined
    case indeterminate
}

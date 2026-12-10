import Foundation
#if canImport(PayabliCardReaderCore)
    internal import PayabliCardReaderCore

    /// What `startReading()` asks of a prepared reader: the charge, and releasing the reader afterwards.
    ///
    /// A test supplies its own, because the vendored reader reads the card through `PaymentCardReader`
    /// and a simulator has none.
    protocol ReaderCharging: AnyObject {
        /// Reads a card and sends the charge to the processor.
        ///
        /// - Parameters:
        ///   - clientRequestId: the id the processor request carries and its signature covers.
        ///   - amount: the amount charged.
        ///   - transactionType: the kind of charge.
        ///   - transactionDetailsRequest: the merchant's transaction and order ids for the charge.
        ///   - referenceTransactionDetailsRequest: the earlier transaction a capture refers to, if any.
        ///   - paymentTokenSourceRequest: a stored payment token to charge instead of reading a card, if any.
        /// - Returns: the processor's response.
        func charges(
            clientRequestId: String,
            amount: Decimal,
            transactionType: PaymentTransactionType,
            transactionDetailsRequest: Models.TransactionDetailsRequest,
            referenceTransactionDetailsRequest: Models.ReferenceTransactionDetailsRequest?,
            paymentTokenSourceRequest: Models.PaymentTokenSourceRequest?
        ) async throws -> Models.CommerceHubResponse

        /// Ends the reader's session and its event subscription. The adapter calls it only on a reader it is
        /// discarding, before it builds another or after a cleanup, because the platform allows one card
        /// reader per process.
        func finalize()
    }

    @available(iOS 18.0, *)
    extension FiservTTPCardReader: ReaderCharging {}
#endif

import Foundation
import PayabliSDKCore

// MARK: - Charge pipeline

/// Result of a `PATCH /MoneyIn/update/{id}` attempt — typed so the caller
/// sees the failure reason without re-reading logs.
private enum TTPUpdateOutcome {
    case succeeded
    case failed(
        reason: String,
        retryAfter: TimeInterval?,
        noRecord: NoRecordRefusal?,
        httpStatus: Int?,
        rawCode: String?,
        detail: String?
    )
}

/// A close refused because the processor holds no record of the payment, read from the code alone.
enum NoRecordRefusal {
    /// The processor has no record of the payment.
    case notFound
    /// The processor refused the merchant's account.
    case merchantRefused

    private static let codes: [String: NoRecordRefusal] = ["E9070": .notFound, "E9071": .merchantRefused]

    /// Reads a close's refusal by its code, and fails for any code that is not a no-record one.
    ///
    /// - Parameter error: what a close failed with.
    init?(_ error: Error) {
        guard let code = (error as? any PayabliError)?.rawCode, let refusal = Self.codes[code] else { return nil }
        self = refusal
    }

    /// The failure a charge reports when this refusal closes its failed read: the card was not charged.
    ///
    /// - Parameter paymentTransId: the payment the close was for.
    /// - Parameter httpStatus: the close's status.
    /// - Parameter rawCode: the code the close was refused with.
    /// - Parameter detail: the service's words on the refusal.
    /// - Returns: the payment not taken, or the merchant's account refused.
    func failure(paymentTransId: String, httpStatus: Int?, rawCode: String?, detail: String?) -> PayabliTTPError {
        switch self {
        case .notFound:
            .paymentNotTaken(paymentTransId: paymentTransId, httpStatus: httpStatus, rawCode: rawCode, detail: detail)
        case .merchantRefused:
            .merchantCredentialsRefused(
                paymentTransId: paymentTransId,
                httpStatus: httpStatus,
                rawCode: rawCode,
                detail: detail
            )
        }
    }
}

@available(iOS 18.0, *)
@MainActor
extension PayabliTTP {
    /// Charges a sale.
    ///
    /// Threads the `paymentDetails` / `customer` / `invoice` / `orderDescription`
    /// snapshot through the 3-step flow:
    ///   1. `POST /MoneyIn/initiate` — backend mints the `paymentTransId`.
    ///   2. `provider.startReading(_:)` — NFC tap. `paymentTransId` wires as
    ///      both `merchantTransactionId` and `merchantOrderId`.
    ///   3. `PATCH /MoneyIn/update/{paymentTransId}` — only the provider
    ///      response travels; everything else was persisted at step 1.
    ///
    /// Every charge opens under a key of its own. One whose outcome is unknown keeps it for four minutes, and only
    /// `attempt: .retry` resends it, describing the same amount, service fee, currency and any invoice number it set.
    /// A retry refused before anything is sent says why: `RETRY_NOT_SAME_PAYMENT`, `PAYMENT_REFERENCE_OPEN` or
    /// `TERMINAL_NOT_READY`.
    ///
    /// - Parameters:
    ///   - paymentDetails: the amount, service fee and currency to charge.
    ///   - customer: the customer to attach, empty when the caller passes none.
    ///   - invoice: the invoice to attach, whose `invoiceNumber` reaches the read.
    ///   - orderDescription: an order description, trimmed, with a blank one dropped.
    ///   - attempt: `.retry` to repeat the most recent charge whose outcome is unknown; `.newPayment` otherwise.
    /// - Returns: the transaction result, carrying the `paymentTransId` minted at initiate.
    public func charge(
        paymentDetails: PayabliTTPPaymentDetails,
        customer: PayabliTTPCustomerData = PayabliTTPCustomerData(),
        invoice: PayabliTTPInvoiceData = PayabliTTPInvoiceData(),
        orderDescription: String? = nil,
        attempt: PayabliAttempt = .newPayment
    ) async throws -> TransactionResult {
        let progress = ChargeProgress()
        let sale = ChargeDescription(paymentDetails: paymentDetails, invoice: invoice)
        let clock = ContinuousClock()
        let start = clock.now
        reports.chargeStarted()
        do {
            let result = try await holdingSessionSetup(attempt: attempt, sale: sale) {
                do {
                    return try await runCharge(
                        paymentDetails: paymentDetails,
                        customer: customer,
                        invoice: invoice,
                        orderDescription: orderDescription,
                        attempt: attempt,
                        sale: sale,
                        progress: progress
                    )
                } catch {
                    // A retry refused before its key was reserved still describes the held sale, whose outcome is
                    // unknown. Asked while the gate is held, so no other charge can settle that key under the read.
                    if attempt == .retry, !progress.reserved {
                        progress.retriesHeldSale = chargeKeys.holdsRetryOf(
                            entry: entryPoint,
                            environment: environment,
                            description: sale
                        )
                    }
                    throw error
                }
            }
            reports.chargeSucceeded(after: clock.now - start)
            return result
        } catch {
            let told = TapToPayErrorTranslation.hostError(
                for: error,
                chargeOf: progress.paymentTransId,
                askedForCard: progress.askedForCard,
                resentKey: progress.resentKey,
                retriesHeldSale: progress.retriesHeldSale
            )
            reports.chargeEnded(
                error,
                told: told,
                askedForCard: progress.askedForCard,
                withdrawn: error is CancellationError || progress.readCancelled,
                after: clock.now - start
            )
            throw told
        }
    }

    private func runCharge(
        paymentDetails: PayabliTTPPaymentDetails,
        customer: PayabliTTPCustomerData,
        invoice: PayabliTTPInvoiceData,
        orderDescription: String?,
        attempt: PayabliAttempt,
        sale: ChargeDescription,
        progress: ChargeProgress
    ) async throws -> TransactionResult {
        // Called directly: `reinitialize()` would wait on the gate this charge holds. Its own task keeps a
        // cancelled charge from stopping the repair.
        try await Task { @MainActor in try await self.runReinitializeIfNeeded() }.value

        let charge = try enterCharge()
        defer { leaveCharge(charge) }

        // Match the trim/blank-to-nil semantics that `PayabliTTPCustomerData`
        // and `PayabliTTPInvoiceData` apply to their string fields, so a
        // whitespace-only description doesn't reach the wire as a padded
        // value.
        let trimmedOrderDescription = orderDescription?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedOrderDescription = (trimmedOrderDescription?.isEmpty ?? true)
            ? nil
            : trimmedOrderDescription

        let context = TTPTransactionContext(
            paymentDetails: paymentDetails,
            customer: customer,
            invoice: invoice,
            orderDescription: cleanedOrderDescription
        )

        logChargeStart(paymentDetails: paymentDetails, customer: customer)

        let deviceId = try chargingDeviceId(for: charge)
        // After the checks, so a charge that never reaches the wire holds no key.
        let reservation = try chargeKeys.reserve(
            entry: entryPoint,
            environment: environment,
            attempt: attempt,
            description: sale
        )
        progress.reserved = true
        progress.resentKey = reservation.reused
        var arrivedAt: ContinuousClock.Instant? = reservation.reservedAt
        defer {
            chargeKeys.supersede(entry: entryPoint, environment: environment, key: reservation.key, arrivedAt: arrivedAt)
        }
        let mark = PayabliSendMark()
        do {
            return try await runOpening(
                context: context,
                deviceId: deviceId,
                reservation: reservation,
                mark: mark,
                charge: charge,
                progress: progress
            )
        } catch let sent {
            // Only a resent key is held, so a new key's refusal reads as the answer itself.
            let error = reservation.reused ? sent : (sent as? ChargeKeyRefusal)?.answer ?? sent
            if !progress.askedForCard {
                // A refused key extends no marker an earlier send wrote, and a send that never left writes none. Any
                // other answer means the service saw the key.
                if progress.paymentTransId == nil, !mark.mayHaveLeft || error is ChargeKeyRefusal {
                    arrivedAt = nil
                }
                // No card was asked for, so a fresh key protects no sale. An opening answered with a code that leaves
                // its outcome open may have been taken, so its key stays held for the retry.
                if (error as? PayabliTTPError)?.capture != .unknown {
                    settleFresh(reservation)
                }
                // A paypoint the service refuses card-present for stays refused, so the session says so rather
                // than arming a reader for every later charge to refuse again.
                if case PayabliTTPError.cardPresentNotEnabled = error {
                    markError(error)
                    syncPublished()
                }
            }
            throw error
        }
    }

    /// Opens the payment under `reservation`'s key, reads the card and closes the payment.
    ///
    /// - Parameter context: the payment's details, customer, invoice and description, as the caller gave them.
    /// - Parameter deviceId: the device handle the opening's payment method carries.
    /// - Parameter reservation: the key the opening sends, and whether it was already held.
    /// - Parameter mark: set when the opening reaches the HTTP layer.
    /// - Parameter charge: the charge holding the session.
    /// - Parameter progress: how far the charge got, which decides what its failure tells a host.
    /// - Returns: the transaction result, on an approval the close confirmed.
    private func runOpening(
        context: TTPTransactionContext,
        deviceId: String,
        reservation: ChargeKeyStore.Reservation,
        mark: PayabliSendMark,
        charge: Int,
        progress: ChargeProgress
    ) async throws -> TransactionResult {
        // Step 1 — backend mints the paymentTransId.
        let openedPayment = try await PayabliSendMark.$current.withValue(mark) {
            try await transactionClient.initiate(
                entryPoint: entryPoint,
                deviceId: deviceId,
                idempotencyKey: reservation.key,
                paymentDetails: context.paymentDetails,
                customer: context.customer,
                invoice: context.invoice,
                orderDescription: context.orderDescription
            )
        }
        let paymentTransId = openedPayment.id
        opened(paymentTransId, progress: progress)

        // Again here, because a replacement can land while the payment opens, and by then the reader may be armed
        // for another merchant.
        if !isLive() {
            try await refuseRetiredCharge(paymentTransId: paymentTransId, charge: charge, resentKey: reservation.reused)
        }

        // Step 2 — NFC tap.
        let readRequest = Self.readRequest(context, payment: openedPayment)
        let readResult: CardReadResult
        let generation = SessionSetupGate.shared.readerGeneration
        // Set before the reader is asked, not after it answers: the processor can take the sale before the
        // answer arrives.
        progress.askedForCard = true
        recordChargeActivity(.waitingForCard, for: charge)
        do {
            readResult = try await readCard(readRequest, paymentTransId: paymentTransId)
        } catch {
            let failure = readFailure(error, paymentTransId: paymentTransId)
            progress.readCancelled = error is CancellationError
                || (TapToPayErrorTranslation.hostError(for: failure) as? any PayabliError)?.type == .userCancelled
            let touchedNoCard = Self.touchedNoCard(failure)

            // Best-effort backend notify so the transaction isn't left dangling.
            // Its outcome does not change what the caller is told.
            recordChargeActivity(.closing, for: charge)
            let description = String(describing: error)
            let close = await tryUpdate(capture: Self.readCapture(failure, paymentTransId, reservation)) { [transactionClient] in
                try await transactionClient.updateAfterFailedRead(paymentTransId: paymentTransId, description: description)
            }
            // A close that lands keeps the key: the tap's answer is unknown. The processor holding no record of the
            // payment says nothing was captured, and so does a read that never reached a card, whatever the close
            // answers.
            if case .failed(_, _, noRecord: .some, _, _, _) = close {
                settleFresh(reservation)
                if touchedNoCard {
                    logger.info("[charge] the close found no record of a payment whose read never reached a card")
                }
            } else if touchedNoCard {
                settleFresh(reservation)
            }

            // Expired after the close, so `closing` is published first. Only while the reader that failed is
            // still the current one. The gate keeps every other setup out until the charge returns, so this
            // compares equal unless that guarantee breaks.
            if generation == SessionSetupGate.shared.readerGeneration, readerFailureInvalidatesSession(error) {
                sessionManager.settle(to: .sessionExpired)
                syncPublished()
            }
            // The no-record close says this charge took nothing, so it replaces the read's failure — but only
            // where this run minted the key: a resent key names an earlier charge, which it cannot settle. A read
            // that never reached a card keeps its 3017, which already says nothing was taken.
            if case let .failed(_, _, noRecord?, httpStatus, rawCode, detail) = close, !reservation.reused,
               !touchedNoCard
            {
                throw noRecord.failure(paymentTransId: paymentTransId, httpStatus: httpStatus, rawCode: rawCode, detail: detail)
            }
            throw failure
        }

        recordChargeActivity(.closing, for: charge)
        return try await runSuccessUpdate(paymentTransId: paymentTransId, readResult: readResult, reservation: reservation)
    }

    /// The reader's parameters for the payment the opening returned.
    ///
    /// - Parameter context: the charge's amounts, customer and invoice.
    /// - Parameter payment: the payment the opening minted.
    /// - Returns: the request the reader is asked with.
    private static func readRequest(_ context: TTPTransactionContext, payment: OpenedPayment) -> CardReadRequest {
        CardReadRequest(
            amount: context.paymentDetails.amount,
            merchantTransactionId: payment.id,
            loggedTransactionId: payment.loggedId,
            merchantOrderId: payment.id,
            merchantInvoiceNumber: context.invoice.invoiceNumber,
            customer: context.customer,
            invoice: context.invoice
        )
    }

    /// Records the payment this charge opened. Only the newest payment on an entry point can be closed from what is
    /// held, so whatever was held there is dropped.
    ///
    /// - Parameter paymentTransId: the payment the opening minted.
    /// - Parameter progress: how far the charge got.
    private func opened(_ paymentTransId: String, progress: ChargeProgress) {
        progress.paymentTransId = paymentTransId
        heldPayments.dropAny(entry: entryPoint, environment: environment)
    }

    /// Releases a key this charge minted, because its charge reached an outcome not in doubt. A resent key names an
    /// earlier charge, so nothing this one learns settles it.
    ///
    /// - Parameter reservation: the key the charge sent, and whether it was already held.
    private func settleFresh(_ reservation: ChargeKeyStore.Reservation) {
        guard !reservation.reused else { return }
        chargeKeys.settle(entry: entryPoint, environment: environment, key: reservation.key)
    }

    /// What the host is told about the money when the close after a failed read fails.
    ///
    /// - Parameter failure: the read's failure.
    /// - Parameter paymentTransId: the payment the charge opened.
    /// - Parameter reservation: the key the charge sent, and whether it was already held.
    /// - Returns: a function of whether the close's refusal says the processor holds no record of the payment. It
    ///   answers not charged for that refusal under a key this charge minted, and otherwise the read failure's capture.
    private static func readCapture(
        _ failure: Error,
        _ paymentTransId: String,
        _ reservation: ChargeKeyStore.Reservation
    ) -> (_ processorHasNoRecord: Bool) -> PayabliTTPCapture {
        { processorHasNoRecord in
            if processorHasNoRecord, !reservation.reused {
                return .notCharged
            }
            let told = TapToPayErrorTranslation.hostError(
                for: failure,
                chargeOf: paymentTransId,
                askedForCard: true,
                resentKey: reservation.reused
            )
            return (told as? TapToPayError)?.capture ?? .unknown
        }
    }

    /// Whether a read failed before the reader reached a card, so the charge took nothing.
    ///
    /// - Parameter failure: the read's failure, as the caller is told it.
    /// - Returns: `true` where the reader session was gone before the read began.
    private static func touchedNoCard(_ failure: Error) -> Bool {
        guard case PayabliTTPError.readerSessionExpired(_, .notCharged) = failure else { return false }
        return true
    }

    /// Step 3 — the update, sent whatever the processor answered, with the payment held until it lands. Only an
    /// approval is a payment, and a refusal stays a refusal even when the update then fails.
    ///
    /// - Parameter paymentTransId: the transaction the update closes, minted at initiate.
    /// - Parameter readResult: what the reader read, whose outcome decides the capture.
    /// - Parameter reservation: the key the charge sent, settled once the outcome is definite.
    /// - Returns: the transaction's result, on an approval the update confirmed.
    private func runSuccessUpdate(
        paymentTransId: String,
        readResult: CardReadResult,
        reservation: ChargeKeyStore.Reservation
    ) async throws -> TransactionResult {
        let payment = HeldPayment(
            paymentTransId: paymentTransId,
            outcome: readResult.outcome,
            key: reservation.key,
            resentKey: reservation.reused
        )
        heldPayments.hold(payment, entry: entryPoint, environment: environment)
        let update = await tryUpdate(capture: { _ in payment.capture }) { [transactionClient] in
            try await transactionClient.update(paymentTransId: paymentTransId, result: readResult)
        }
        if case .succeeded = update {
            heldPayments.drop(paymentTransId, entry: entryPoint, environment: environment)
        }

        let capture: PayabliTTPCapture
        switch readResult.outcome {
        case .declined:
            settleFresh(reservation)
            throw PayabliTTPError.cardDeclined(paymentTransId: paymentTransId, processorState: readResult.providerState)
        case .approved:
            capture = .charged
        case .indeterminate:
            capture = .unknown
        }

        switch update {
        case .succeeded where capture == .charged:
            settleFresh(reservation)
            return TransactionResult(paymentTransId: paymentTransId)
        case .succeeded:
            throw PayabliTTPError.outcomeUnknown(paymentTransId: paymentTransId, processorState: readResult.providerState)
        case let .failed(reason, retryAfter, _, httpStatus, rawCode, _):
            throw PayabliTTPError.updateFailed(
                reason: reason,
                paymentTransId: paymentTransId,
                capture: capture,
                retryAfter: retryAfter,
                httpStatus: httpStatus,
                rawCode: rawCode
            )
        }
    }

    /// `@objc` companion to `charge(paymentDetails:customer:invoice:orderDescription:attempt:)`.
    ///
    /// On success the completion is invoked with a non-nil
    /// `PayabliTTPTransactionResultObjC` and `nil` error. On failure the
    /// completion receives a nil result and an `NSError`, a ``TapToPayError``
    /// with its catalog number as the code. The completion is always invoked
    /// on the main thread.
    ///
    /// A `currency` or `attempt` that names no case completes with `VALIDATION_ERROR` before anything is sent.
    ///
    /// - Parameters:
    ///   - request: the payment details, and the customer, invoice, description and attempt where they are set.
    ///   - completion: the result, or the error the charge failed with.
    @objc public func charge(
        _ request: PayabliTTPChargeRequestObjC,
        completion: @escaping (PayabliTTPTransactionResultObjC?, NSError?) -> Void
    ) {
        let swiftDetails: PayabliTTPPaymentDetails
        let attempt: PayabliAttempt
        do {
            swiftDetails = try request.paymentDetails.toSwift()
            attempt = try request.validatedAttempt()
        } catch {
            Task { @MainActor in completion(nil, error.toPayabliNSError()) }
            return
        }
        let swiftCustomer = request.customer?.toSwift() ?? PayabliTTPCustomerData()
        let swiftInvoice = request.invoice?.toSwift() ?? PayabliTTPInvoiceData()
        let orderDescription = request.orderDescription

        Task { @MainActor in
            do {
                let result = try await self.charge(
                    paymentDetails: swiftDetails,
                    customer: swiftCustomer,
                    invoice: swiftInvoice,
                    orderDescription: orderDescription,
                    attempt: attempt
                )
                completion(PayabliTTPTransactionResultObjC(result), nil)
            } catch {
                completion(nil, error.toPayabliNSError())
            }
        }
    }

    // MARK: - Charge helpers

    /// Holds the reader for a new charge and names it, or throws when the session is not ready.
    ///
    /// - Returns: the charge's name, held until `leaveCharge` releases it.
    /// Ends a charge whose session was replaced while its payment opened: the card is not read, the opened payment's
    /// close is attempted, and the terminal lands `.failed(reason: .sessionEnded)`.
    ///
    /// - Parameter paymentTransId: the payment the charge opened.
    /// - Parameter charge: the charge holding the session.
    /// - Parameter resentKey: whether the charge resent a key held for an earlier one, whose outcome is then unknown.
    /// - Throws: `sessionNotInitialized`, carrying the opened payment and `capture: .notCharged`.
    private func refuseRetiredCharge(paymentTransId: String, charge: Int, resentKey: Bool) async throws -> Never {
        recordChargeActivity(.closing, for: charge)
        let reason = Self.retiredReason
        let capture: PayabliTTPCapture = resentKey ? .unknown : .notCharged
        _ = await tryUpdate(capture: { _ in capture }) { [transactionClient] in
            try await transactionClient.updateAfterFailedRead(paymentTransId: paymentTransId, description: reason)
        }
        sessionManager.failCharge(.sessionEnded, for: charge)
        syncPublished()
        throw TapToPayError(
            type: .sessionNotInitialized,
            reason: Self.retiredReason,
            detail: nil,
            paymentTransId: paymentTransId,
            capture: .notCharged
        )
    }

    private func enterCharge() throws -> Int {
        guard let charge = sessionManager.beginCharge() else {
            throw PayabliTTPError.notReady(current: sessionState)
        }
        syncPublished()
        return charge
    }

    private func leaveCharge(_ charge: Int) {
        sessionManager.endCharge(charge)
        syncPublished()
    }

    func recordChargeActivity(_ activity: TapToPayChargeActivity, for charge: Int) {
        sessionManager.recordChargeActivity(activity, for: charge)
        syncPublished()
    }

    /// Asks the reader for a card, reporting the read's start and how it ended.
    ///
    /// - Parameter request: the read, as the reader is asked for it.
    /// - Parameter paymentTransId: the payment the read belongs to.
    /// - Returns: what the reader read.
    private func readCard(_ request: CardReadRequest, paymentTransId: String) async throws -> CardReadResult {
        let start = ContinuousClock.now
        reports.nfcStarted()
        do {
            let result = try await provider.startReading(request)
            reports.nfcSucceeded(after: ContinuousClock.now - start)
            return result
        } catch {
            reports.nfcEnded(error, failure: readFailure(error, paymentTransId: paymentTransId), after: ContinuousClock.now - start)
            throw error
        }
    }

    /// The case the reader raised, with the payment it opened. Any other SDK failure, a core one or a cancellation
    /// included, is reported as `nfcFailed`; an error the SDK did not expect is returned unchanged.
    ///
    /// - Parameter error: what the reader threw, before the charge attached its payment.
    /// - Parameter paymentTransId: the payment the failure is attached to, minted at initiate.
    /// - Returns: the failure the caller is told, carrying the payment.
    private func readFailure(_ error: Error, paymentTransId: String) -> Error {
        if let classified = error as? TapToPayError {
            return classified
        }
        switch error as? PayabliTTPError {
        case let .nfcFailed(reason, _):
            return PayabliTTPError.nfcFailed(reason: reason, paymentTransId: paymentTransId)
        case let .readerSetupFailed(reason, _):
            return PayabliTTPError.readerSetupFailed(reason: reason, paymentTransId: paymentTransId)
        case let .guardFailed(reason, _):
            return PayabliTTPError.guardFailed(reason: reason, paymentTransId: paymentTransId)
        case .readerOSVersionNotSupported:
            return PayabliTTPError.readerOSVersionNotSupported(paymentTransId: paymentTransId, capture: .unknown)
        case let .readerDeviceRefused(reason, _, _, refusal):
            return PayabliTTPError.readerDeviceRefused(
                reason: reason,
                paymentTransId: paymentTransId,
                capture: .unknown,
                refusal: refusal
            )
        case let .readerUnavailable(reason, _, _, refusal):
            return PayabliTTPError.readerUnavailable(
                reason: reason,
                paymentTransId: paymentTransId,
                capture: .unknown,
                refusal: refusal
            )
        case let .readerSessionExpired(_, capture):
            return PayabliTTPError.readerSessionExpired(paymentTransId: paymentTransId, capture: capture)
        case let .some(ttpError):
            return PayabliTTPError.nfcFailed(reason: ttpError.localizedDescription, paymentTransId: paymentTransId)
        case .none where error is any PayabliError || error is CancellationError:
            return PayabliTTPError.nfcFailed(reason: String(describing: error), paymentTransId: paymentTransId)
        case .none:
            return error
        }
    }

    /// The device the opening charges as. Fails loudly if `deviceId` is missing — otherwise any later
    /// `PATCH /update/{id}` would 400 on a non-existent transaction.
    ///
    /// - Parameter charge: the charge's name, marked failed where `deviceId` is missing.
    /// - Returns: the device handle the opening's payment method carries.
    private func chargingDeviceId(for charge: Int) throws -> String {
        // Read at the point of use: the binding can be replaced between calls, and
        // a copy taken earlier names a device this request cannot sign for.
        guard let deviceId = try attestation.cachedDeviceId(for: entryPoint) else {
            // Lands failed: ending ready would send every retry back to this line.
            sessionManager.failCharge(.deviceSetupRequired, for: charge)
            syncPublished()
            throw TapToPayError(
                type: .deviceSetupRequired,
                reason: "This device has no stored registration; initialize again",
                detail: nil
            )
        }
        return deviceId
    }

    /// Runs one of the charge's closes in a task the caller does not own, reports it, and returns how it ended. A close
    /// the service never receives leaves the payment open, so a caller that cancels does not stop it.
    ///
    /// - Parameter capture: what the host is told about the money if the close fails, given whether the refusal says
    ///   the processor holds no record of the payment.
    /// - Parameter send: the close to run.
    /// - Returns: what the update ended as: succeeded, or failed with its reason and wait.
    private func tryUpdate(
        capture: @escaping (_ processorHasNoRecord: Bool) -> PayabliTTPCapture,
        _ send: @escaping @Sendable () async throws -> Void
    ) async -> TTPUpdateOutcome {
        await Task { @MainActor in
            let clock = ContinuousClock()
            let start = clock.now
            self.reports.closeStarted(.charge)
            do {
                try await send()
                self.reports.closeSucceeded(.charge, after: clock.now - start)
                return .succeeded
            } catch {
                let noRecord = NoRecordRefusal(error)
                self.reports.closeFailed(
                    error,
                    origin: .charge,
                    capture: capture(noRecord != nil),
                    processorHasNoRecord: noRecord != nil,
                    type: .paymentNotClosed,
                    after: clock.now - start
                )
                return Self.outcome(of: error, noRecord: noRecord)
            }
        }.value
    }

    /// - Parameter error: what a close failed with.
    /// - Parameter noRecord: the refusal saying the processor holds no record of the payment, if it is one.
    /// - Returns: the close's failure, with its reason, wait and answer.
    private static func outcome(of error: Error, noRecord: NoRecordRefusal?) -> TTPUpdateOutcome {
        // The caller still gets this surface's vocabulary, so the outcome reads the same whatever
        // layer underneath produced the failure.
        let answer = TapToPayErrorTranslation.answer(of: error)
        return .failed(
            reason: error.localizedDescription,
            retryAfter: (error as? PayabliRetryAfter)?.retryAfter,
            noRecord: noRecord,
            httpStatus: answer.httpStatus,
            rawCode: answer.rawCode,
            detail: (error as? any PayabliError)?.detail
        )
    }

    /// Two lines: the charge summary, then which customer fields the caller
    /// populated. No customer value is emitted at any privacy level.
    ///
    /// - Parameter paymentDetails: the amounts and currency the summary line logs.
    /// - Parameter customer: the customer whose set fields the second line names.
    private func logChargeStart(paymentDetails: PayabliTTPPaymentDetails, customer: PayabliTTPCustomerData) {
        // The invoice number and order description are the merchant's own text, so the line names neither. The amount
        // is written as the reader charges it, and the fee at six places, so a fee made from a `Double` is not redacted.
        logger.info(
            "[charge] → amount=\(paymentDetails.amount.roundedAsCharged) " +
                "serviceFee=\(paymentDetails.serviceFee.roundedForRecord) " +
                "currency=\(paymentDetails.currency.asSent.logged)"
        )

        guard !customer.isEmpty else { return }
        logger.info("[charge] customer \(customer.redactedFieldSummary)")
    }
}

extension PayabliTTPCustomerData {
    /// Which fields the caller set, never what they hold: each is written `field=[REDACTED]` when set and
    /// `field=[nil]` when not. A customer's text has no privacy level it may be logged at.
    var redactedFieldSummary: PayabliLogMessage {
        let fields = [
            CustomerFieldPresence(field: .firstName, isSet: firstName != nil),
            CustomerFieldPresence(field: .lastName, isSet: lastName != nil),
            CustomerFieldPresence(field: .customerNumber, isSet: customerNumber != nil),
            CustomerFieldPresence(field: .customerId, isSet: customerId != nil),
            CustomerFieldPresence(field: .company, isSet: company != nil),
            CustomerFieldPresence(field: .email, isSet: email != nil),
            CustomerFieldPresence(field: .phone, isSet: phone != nil),
            CustomerFieldPresence(field: .billingAddress1, isSet: billingAddress1 != nil),
            CustomerFieldPresence(field: .billingAddress2, isSet: billingAddress2 != nil),
            CustomerFieldPresence(field: .billingCity, isSet: billingCity != nil),
            CustomerFieldPresence(field: .billingState, isSet: billingState != nil),
            CustomerFieldPresence(field: .billingZip, isSet: billingZip != nil),
            CustomerFieldPresence(field: .billingCountry, isSet: billingCountry != nil),
            CustomerFieldPresence(field: .billingEmail, isSet: billingEmail != nil),
            CustomerFieldPresence(field: .billingPhone, isSet: billingPhone != nil),
            CustomerFieldPresence(field: .shippingAddress1, isSet: shippingAddress1 != nil),
            CustomerFieldPresence(field: .shippingAddress2, isSet: shippingAddress2 != nil),
            CustomerFieldPresence(field: .shippingCity, isSet: shippingCity != nil),
            CustomerFieldPresence(field: .shippingState, isSet: shippingState != nil),
            CustomerFieldPresence(field: .shippingZip, isSet: shippingZip != nil),
            CustomerFieldPresence(field: .shippingCountry, isSet: shippingCountry != nil)
        ]
        return "\(fields)"
    }
}

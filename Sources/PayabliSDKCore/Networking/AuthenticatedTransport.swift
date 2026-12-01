import Foundation

/// Replaces a refused credential once, and replays the request under the new one where that is safe.
/// A second refusal is terminal.
///
/// The bearer is attached by `base`'s chain, not here, so a request that skips this layer still
/// carries its credential.
///
/// Which statuses count as a refusal is `recovery`'s; whether the request may be sent again is this
/// layer's. Keeping them apart is what stops a widened refusal from also widening what gets replayed.
struct AuthenticatedTransport: PayabliTransport {
    private let base: any PayabliTransport
    private let auth: PayabliAuth
    private let recovery: any AuthRecoveryPolicy
    private let logger: PayabliLogger
    private let onUnrecoverable: @Sendable (PayabliGenericError) -> Void

    /// `.network`, not `.auth`: recovering, or giving up on it, is this layer's decision and not the
    /// holder's. The logger is required rather than defaulted, so no composition can build its own and
    /// leave a caller's substitution reaching nothing.
    ///
    /// - Parameter base: the transport performing each attempt, whose chain attaches the bearer.
    /// - Parameter auth: the holder that replaces a refused credential, once.
    /// - Parameter recovery: what counts as a credential refusal; 401 only, by default.
    /// - Parameter logger: the logger, required rather than defaulted, so a caller's substitution reaches it.
    /// - Parameter onUnrecoverable: told once this layer has finished the session, with the failure that finished it.
    init(
        base: any PayabliTransport,
        auth: PayabliAuth,
        recovery: any AuthRecoveryPolicy = DefaultAuthRecoveryPolicy(),
        logger: PayabliLogger,
        onUnrecoverable: @escaping @Sendable (PayabliGenericError) -> Void = { _ in }
    ) {
        self.base = base
        self.auth = auth
        self.recovery = recovery
        self.logger = logger
        self.onUnrecoverable = onUnrecoverable
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        // Fails without a round trip once the holder is finished. The holder refuses a new mint on its own,
        // so this saves a send rather than guarding one.
        if let failure = auth.terminalFailure {
            throw request.sendsOnHeldCredentialOnly ? BearerDecoration.noneHeld() : failure
        }

        let stamped = SentToken()
        let firstAttempt = try await SentToken.$current.withValue(stamped) {
            try await base.perform(request)
        }
        // A 401 is refused before the service acts on a request, so that send ran nothing, unless the request declares
        // the answer an open outcome; a replay marks again at its own hand-off.
        lowerTheMarkOnA401(firstAttempt, of: request)

        guard recovery.isCredentialRejection(firstAttempt) else {
            return firstAttempt
        }

        if await declinesRecovery(of: request, rejectedBy: firstAttempt, carrying: stamped) {
            return firstAttempt
        }

        logger.info(
            "credential rejected: attempting recovery"
                + " (\(request.method.rawValue) \(firstAttempt.statusCode))"
        )

        // The token the chain stamped, not one read earlier: a rotation between the two reads would make them
        // disagree, and reporting the earlier one replays the credential just refused.
        _ = try await PayabliSendMark.$current.withValue(nil) {
            let rejected = if let sent = stamped.value {
                sent
            } else {
                try await auth.currentAccessToken()
            }
            return try await auth.invalidateAndRefresh(rejectedToken: rejected)
        }

        // Asked here rather than inside the holder, because a refresh answers from several places: a
        // caller inside its own provider gets the current token, a token another request already rotated
        // comes back without waiting, and only the joining path passes a check. Sending the request again
        // is this layer's decision, so this is where the caller's cancellation has to stop it.
        try Task.checkCancellation()

        // Refreshing first and deciding after: a refused credential is worth replacing whether or not
        // this particular request may be sent again, so the next one starts from a clean one.
        guard mayReplay(request, rejectedBy: firstAttempt) else {
            logger.warning(
                "replay declined: the method is not idempotent and the status was not 401"
                    + " (\(request.method.rawValue) \(firstAttempt.statusCode))"
            )
            return firstAttempt
        }

        // Re-entering the transport re-runs the chain, which reads the refreshed token.
        logger.debug("replaying \(request.method.rawValue) under the current credential")
        let replayed = SentToken()
        let secondAttempt = try await SentToken.$current.withValue(replayed) {
            try await base.perform(request)
        }
        lowerTheMarkOnA401(secondAttempt, of: request)
        if recovery.isCredentialRejection(secondAttempt), !request.isCallerRefusal(secondAttempt),
           !request.isOpenOutcome(secondAttempt)
        {
            logger.warning(
                "recovery exhausted: the replay was refused too"
                    + " (\(request.method.rawValue) \(secondAttempt.statusCode))"
            )
            throw await finishingTheSession(refusedOn: replayed, answeredWith: secondAttempt)
        }
        return secondAttempt
    }

    /// Lowers the payment's send mark when `attempt` was answered 401, since the service ran nothing for it, unless
    /// `request` declares the answer an open outcome.
    ///
    /// - Parameter attempt: one send's answer.
    /// - Parameter request: the request whose declaration decides whether the service ran it.
    private func lowerTheMarkOnA401(_ attempt: PayabliResponse, of request: PayabliRequest) {
        if attempt.statusCode == 401, !request.isOpenOutcome(attempt) {
            PayabliSendMark.current?.lower()
        }
    }

    /// Whether `rejection` goes back to the caller unrecovered: the route pins its credential, the answer leaves the
    /// outcome open, or the route refused the caller rather than the credential.
    ///
    /// - Parameter request: the request whose route decides.
    /// - Parameter rejection: the credential rejection its first attempt received.
    /// - Parameter stamped: the token that attempt carried.
    /// - Returns: true when no refresh or replay follows.
    private func declinesRecovery(
        of request: PayabliRequest,
        rejectedBy rejection: PayabliResponse,
        carrying stamped: SentToken
    ) async -> Bool {
        // Above the refresh, which is the half that breaks a pinned credential. The caller renews the token
        // once the sequence it belongs to has ended.
        if request.isCredentialPinned {
            logger.warning(
                "recovery declined: the route pins the credential it was sent"
                    + " (\(request.method.rawValue) \(rejection.statusCode))"
            )
            if let sent = stamped.value {
                await auth.recordPinnedRefusal(of: sent)
            }
            return true
        }

        // A refresh calls the host's provider, which this request never does.
        if request.sendsOnHeldCredentialOnly {
            logger.warning(
                "recovery declined: the route sends on the held credential only"
                    + " (\(request.method.rawValue) \(rejection.statusCode))"
            )
            return true
        }
        // Before the refresh: the service ran the request, so a replay could run it twice.
        if request.isOpenOutcome(rejection) {
            logger.warning(
                "recovery declined: the answer leaves the outcome open"
                    + " (\(request.method.rawValue) \(rejection.statusCode))"
            )
            return true
        }
        // Before the refresh: a fresh credential would be refused for this caller too.
        if request.isCallerRefusal(rejection) {
            logger.warning(
                "recovery declined: the route refused this caller rather than its credential"
                    + " (\(request.method.rawValue) \(rejection.statusCode))"
            )
            return true
        }
        return false
    }

    /// Finishes the session on a replay refused in turn, unless its token has moved on or is being replaced: then the
    /// refusal is about a token. The holder decides and records that in one turn, and keeps the failure without the
    /// answer's status and code, because every later request on a finished session throws it unsent.
    ///
    /// - Parameter replayed: the token the refused replay carried, if one was stamped.
    /// - Parameter refusal: the answer to that replay, whose status and code the returned failure carries.
    /// - Returns: the failure the caller throws.
    private func finishingTheSession(
        refusedOn replayed: SentToken,
        answeredWith refusal: PayabliResponse
    ) async -> PayabliGenericError {
        let exhausted = recovery.exhausted()
        let finished: Bool
        if let sent = replayed.value {
            finished = await auth.finishIfSettled(on: sent, with: exhausted)
        } else {
            // Nothing stamped means the replay carried no bearer, which is not a state to be lenient about.
            await auth.finish(with: exhausted)
            finished = true
        }
        // After the holder has recorded it, so the session is never told of a finish the holder could still undo.
        if finished {
            onUnrecoverable(exhausted)
        }
        return recovery.exhausted(by: refusal)
    }

    /// Whether sending `request` a second time is defensible after `rejection`.
    /// A 401 was refused before the request was processed, so replaying one cannot execute it twice.
    /// It lives here rather than on `AuthRecoveryPolicy`, so widening rejections does not widen what gets replayed.
    ///
    /// - Parameter request: the request whose replay is decided, its method the signal for a non-401 status.
    /// - Parameter rejection: the response that refused the credential, whose status carries the 401 argument.
    /// - Returns: whether the replay may run.
    private func mayReplay(_ request: PayabliRequest, rejectedBy rejection: PayabliResponse) -> Bool {
        rejection.statusCode == 401 || request.method.isIdempotent
    }

    /// `base`'s overload maps a 401 to a typed error, so this decodes after its own `perform`.
    ///
    /// - Parameter request: the request to send through this transport's own recovery.
    /// - Parameter decoding: the type the envelope's `data` decodes as.
    /// - Returns: the decoded envelope, after a non-2xx answer already became a typed error.
    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        let response = try await perform(request)
        try mapPayabliHTTPError(response: response)
        return try decodePayabliV2Envelope(T.self, from: response)
    }
}

/// RFC 9110 Section 9.2.2: "Of the request methods defined by this specification, PUT, DELETE, and safe
/// request methods are idempotent", with Section 9.2.1 naming GET, HEAD, OPTIONS and TRACE as safe.
/// So POST and PATCH are excluded.
private extension HTTPMethod {
    var isIdempotent: Bool {
        switch self {
        case .get, .put, .delete: true
        case .post, .patch: false
        }
    }
}

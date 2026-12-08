import Foundation

/// How a retried operation waits, how long it may take in total, and which failures it retries at all.
///
/// `package`, so the SDK's own modules can name it and an app embedding the SDK cannot. The mechanism it
/// configures is not part of the integration surface, and publishing these knobs would ask an integrator
/// to reason about attempt counts, a budget and a jitter shape to reach behaviour the SDK owns.
///
/// Two bounds exist and they are not the same control. The bound on one HTTP call belongs to the
/// transport, which is where `URLSessionConfiguration`'s timeouts are set. `totalTimeout` here is the
/// second one, covering every attempt and every wait between them. This layer imposes no per-attempt
/// deadline of its own: a deadline here holds an opaque operation, so one that expired mid-refresh would
/// cancel the refresh and the next attempt would present the credential the server just rejected.
///
/// A 401 is not retryable and must not become so. Recovering from one belongs to `AuthenticatedTransport`,
/// which sits below this layer; treating `.tokenExpired` as transient here would loop refresh-and-replay
/// cycles around a credential that is not going to be accepted.
package struct RetryPolicy: Sendable {
    /// Total attempts, not retries. `1` disables retrying without disabling the caller.
    package let maxAttempts: Int
    package let baseDelay: TimeInterval
    package let maxDelay: TimeInterval
    package let multiplier: Double
    package let maxJitter: TimeInterval

    /// One deadline covering every attempt and every wait between them. `nil` installs no deadline at
    /// all, which is not the same as a very large one.
    ///
    /// An attempt is bounded by cancelling it, so the deadline is as tight as the operation is
    /// cancellable. It is honoured exactly for transport work and late for anything that ignores
    /// cancellation.
    package let totalTimeout: TimeInterval?

    /// The longest server-supplied wait worth honouring. A `Retry-After` above this ends the retry rather
    /// than being shortened, because shortening it would ignore the limit the server just stated.
    package let maxRetryAfter: TimeInterval

    package let jitter: Jitter

    /// Whether a failure is worth another attempt. Takes the whole error rather than its code, so a
    /// caller can discriminate on a subtype's fields without this signature changing.
    package let isRetryable: @Sendable (any PayabliError) -> Bool

    package static let defaultMaxAttempts = 3
    package static let defaultBaseDelay: TimeInterval = 1
    package static let defaultMaxDelay: TimeInterval = 8
    package static let defaultMultiplier = 2.0
    package static let defaultMaxJitter: TimeInterval = 0.5
    package static let defaultMaxRetryAfter: TimeInterval = 30

    /// The three codes a failure may be reconsidered under, and nothing else. A code absent from this set
    /// is not retried, so a code added later is un-retryable until someone decides otherwise.
    ///
    /// Membership says the failure could be worth another attempt, never that the call may be repeated.
    /// A server error is reached by a request that may already have been executed, so whether a repeat is
    /// safe belongs to the operation, and the call site is what decides to run under this at all.
    package static let retryableCodes: Set<PayabliErrorType> = [
        .networkError,
        .serverError,
        .rateLimited
    ]

    package static let retryableByCode: @Sendable (any PayabliError) -> Bool = { error in
        guard retryableCodes.contains(error.type) else { return false }

        // A status the HTTP grammar has no room for is read as a server fault, which is what RFC 9110
        // Section 15 asks of a client. Reading it that way is not licence to send the request again:
        // Section 9.2.2 says a client "SHOULD NOT automatically retry a request with a non-idempotent
        // method unless it has some means to know that the request semantics are actually idempotent
        // [...] or some means to detect that the original request was never applied." An unreadable
        // status is no such means, so it is the unclassified case and stops here.
        guard let status = RetryPolicy.httpStatus(of: error) else { return true }
        return status <= 599
    }

    /// The status the response itself carried, where the error kept it.
    ///
    /// - Parameter error: the failure whose kept status is looked for.
    /// - Returns: the status a wrapped server error carried, or `nil` for any other failure.
    private static func httpStatus(of error: any PayabliError) -> Int? {
        guard case let .server(server)? = error as? PayabliPaymentError else { return nil }
        return server.httpStatus
    }

    package static let `default` = RetryPolicy()

    /// Every timing input is checked. A negative delay reaches the sleep and masks the failure it was
    /// retrying, and a multiplier below one shrinks the wait on each attempt instead of growing it.
    ///
    /// - Parameter maxAttempts: total attempts, not retries; `1` disables retrying without disabling the caller.
    /// - Parameter baseDelay: the wait before the second attempt, in seconds.
    /// - Parameter maxDelay: the cap on the computed backoff, in seconds.
    /// - Parameter multiplier: how the backoff grows per attempt.
    /// - Parameter maxJitter: the most added to a capped wait, in seconds.
    /// - Parameter totalTimeout: one deadline over every attempt and wait, or `nil` for none.
    /// - Parameter maxRetryAfter: the longest server-supplied wait worth honouring, in seconds.
    /// - Parameter jitter: how much of its bound is added to each wait.
    /// - Parameter isRetryable: whether a failure is worth another attempt.
    package init(
        maxAttempts: Int = defaultMaxAttempts,
        baseDelay: TimeInterval = defaultBaseDelay,
        maxDelay: TimeInterval = defaultMaxDelay,
        multiplier: Double = defaultMultiplier,
        maxJitter: TimeInterval = defaultMaxJitter,
        totalTimeout: TimeInterval? = nil,
        maxRetryAfter: TimeInterval = defaultMaxRetryAfter,
        jitter: Jitter = .random,
        isRetryable: @escaping @Sendable (any PayabliError) -> Bool = RetryPolicy.retryableByCode
    ) {
        if let problem = Self.rejection(
            maxAttempts: maxAttempts,
            baseDelay: baseDelay,
            maxDelay: maxDelay,
            multiplier: multiplier,
            maxJitter: maxJitter,
            totalTimeout: totalTimeout,
            maxRetryAfter: maxRetryAfter
        ) {
            preconditionFailure("RetryPolicy: \(problem)")
        }

        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.multiplier = multiplier
        self.maxJitter = maxJitter
        self.totalTimeout = totalTimeout
        self.maxRetryAfter = maxRetryAfter
        self.jitter = jitter
        self.isRetryable = isRetryable
    }

    /// Why these values cannot be a policy, or `nil` if they can.
    /// Separate from the initializer so the rules can be read back.
    ///
    /// - Parameter maxAttempts: the total-attempts bound to check.
    /// - Parameter baseDelay: the first wait to check.
    /// - Parameter maxDelay: the capped wait to check.
    /// - Parameter multiplier: the growth to check.
    /// - Parameter maxJitter: the jitter bound to check.
    /// - Parameter totalTimeout: the deadline to check, or `nil`.
    /// - Parameter maxRetryAfter: the server-wait ceiling to check.
    /// - Returns: the first failed rule's complaint, or `nil` when the values make a policy.
    package static func rejection(
        maxAttempts: Int,
        baseDelay: TimeInterval,
        maxDelay: TimeInterval,
        multiplier: Double,
        maxJitter: TimeInterval,
        totalTimeout: TimeInterval?,
        maxRetryAfter: TimeInterval
    ) -> String? {
        // A table rather than a ladder: every duration needs both a range check and a finiteness one,
        // because infinity satisfies `>= 0` and `maxDelay >= baseDelay` and would otherwise reach the
        // clock as an unbounded wait. A NaN fails the range check first, since every comparison to one
        // is false.
        let rules: [(holds: Bool, complaint: String)] = [
            (maxAttempts >= 1, "requires at least 1 attempt"),
            (baseDelay >= 0, "requires a non-negative base delay"),
            (baseDelay.isFinite, "requires a finite base delay"),
            (maxDelay >= baseDelay, "requires a max delay at or above the base delay"),
            (maxDelay.isFinite, "requires a finite max delay"),
            (multiplier >= 1, "requires a multiplier of at least 1"),
            (multiplier.isFinite, "requires a finite multiplier"),
            (maxJitter >= 0, "requires a non-negative jitter bound"),
            (maxJitter.isFinite, "requires a finite jitter bound"),
            // Jitter is added after the cap, so this sum is the longest wait the policy can produce and
            // both halves can be finite while it is not.
            ((maxDelay + maxJitter).isFinite, "requires a finite longest wait"),
            (totalTimeout.map { $0 > 0 } ?? true, "requires a positive total timeout"),
            (totalTimeout.map(\.isFinite) ?? true, "requires a finite total timeout"),
            (maxRetryAfter >= 0, "requires a non-negative retry-after ceiling"),
            (maxRetryAfter.isFinite, "requires a finite retry-after ceiling")
        ]
        return rules.first { !$0.holds }?.complaint
    }

    /// The wait before `attempt`, 1-indexed. Attempt 1 does not wait.
    ///
    /// Jitter is added after the cap, so the longest possible wait is `maxDelay + maxJitter`.
    ///
    /// - Parameter attempt: the attempt the wait precedes, 1-indexed.
    /// - Returns: the wait before it, capped, with jitter added after the cap.
    package func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 1 else { return 0 }

        // A base of zero is a policy with no computed backoff, and zero times any finite growth is zero.
        // Multiplying anyway reaches `0 * .infinity` as soon as the growth overflows, which a large
        // multiplier does in two attempts. The NaN that produces passes every budget comparison, because
        // each is false against one, and reaches the clock as no wait at all. Jitter guards its own
        // closure the same way.
        guard baseDelay > 0 else { return jitter.value(upTo: maxJitter) }

        let exponent = Double(attempt - 2)
        let backoff = min(baseDelay * pow(multiplier, exponent), maxDelay)
        return backoff + jitter.value(upTo: maxJitter)
    }

    /// How much of the jitter bound a given wait takes.
    package struct Jitter: Sendable {
        private let compute: @Sendable (TimeInterval) -> TimeInterval

        package init(_ compute: @escaping @Sendable (TimeInterval) -> TimeInterval) {
            self.compute = compute
        }

        /// The jitter for a wait, clamped to the bound it was given.
        /// The closure is supplied rather than chosen here, so its answer is clamped like every other
        /// timing input.
        ///
        /// - Parameter bound: the most jitter this wait may take.
        /// - Returns: the computed jitter clamped into `0 ... bound`, or `0` when the bound is not positive.
        package func value(upTo bound: TimeInterval) -> TimeInterval {
            guard bound > 0 else { return 0 }
            let computed = compute(bound)
            guard computed.isFinite else { return 0 }
            return min(max(computed, 0), bound)
        }

        /// Uniform across the whole bound, which is what keeps a fleet of clients from retrying together.
        /// The value only spreads retry timing and never reaches a security decision.
        package static let random = Jitter { bound in
            bound <= 0 ? 0 : TimeInterval.random(in: 0 ... bound)
        }

        /// None, for a test asserting an exact schedule.
        package static let none = Jitter { _ in 0 }
    }
}

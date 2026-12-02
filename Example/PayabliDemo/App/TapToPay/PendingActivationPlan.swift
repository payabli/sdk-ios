/// What the Tap to Pay screen does for a session waiting for an activation code, once per activation ID and mode.
/// The automatic path never repeats by itself, because five wrong attempts discard a code.
/// A failed report is sent again on the next trigger, and turning the switch acts again in the new mode.
struct PendingActivationPlan: Equatable {
    /// What to run.
    enum Step: Equatable {
        /// Fetch the code from the token server and activate with it.
        case activateAutomatically(activationId: String)
        /// Report the activation ID to the token server and ask for the code in the sheet.
        case reportActivationId(String)
    }

    /// Why the screen is asking.
    enum Trigger: Equatable {
        case appeared
        case sessionChanged
        case operationEnded
        case switchChanged
        case codeRequested
    }

    private var handledId: String?
    private var handledAutomatically = false
    private var failedReportId: String?

    /// Decides what to run, and records it as run.
    ///
    /// - Parameter pendingActivationId: The session's activation ID while it is pending activation, otherwise `nil`.
    /// - Parameter activatesAutomatically: Whether "Activate automatically" is on.
    /// - Parameter trigger: Why the screen is asking.
    /// - Returns: The step to run, or `nil` when there is nothing to do.
    mutating func step(
        pendingActivationId: String?,
        activatesAutomatically: Bool,
        trigger: Trigger
    ) -> Step? {
        guard let activationId = pendingActivationId else {
            return nil
        }
        let isHandled = activationId == handledId && activatesAutomatically == handledAutomatically
        let retriesReport = !activatesAutomatically && failedReportId == activationId && trigger != .operationEnded
        guard !isHandled || retriesReport else {
            return nil
        }
        handledId = activationId
        handledAutomatically = activatesAutomatically
        failedReportId = nil
        return activatesAutomatically
            ? .activateAutomatically(activationId: activationId)
            : .reportActivationId(activationId)
    }

    /// Records that reporting `activationId` failed, so the next trigger sends it again.
    ///
    /// - Parameter activationId: The ID whose report failed.
    mutating func reportFailed(for activationId: String) {
        failedReportId = activationId
    }

    /// Whether `step` still fits the session after an await: the same activation ID is pending, in the same mode.
    ///
    /// - Parameter step: The step being run.
    /// - Parameter pendingActivationId: The session's activation ID while it is pending activation, otherwise `nil`.
    /// - Parameter activatesAutomatically: Whether "Activate automatically" is on now.
    /// - Returns: `true` when the step may go on.
    static func isCurrent(_ step: Step, pendingActivationId: String?, activatesAutomatically: Bool) -> Bool {
        switch step {
        case let .activateAutomatically(activationId):
            activatesAutomatically && pendingActivationId == activationId
        case let .reportActivationId(activationId):
            !activatesAutomatically && pendingActivationId == activationId
        }
    }

    /// Whether a refused code leaves a session that takes another, so the code sheet is worth showing.
    ///
    /// - Parameter outcome: What the refused activation recorded.
    /// - Parameter session: Where the session is after the refusal.
    /// - Returns: `true` only for a refusal about the code while the session still waits for one.
    static func asksForAnotherCode(after outcome: TapToPayActivationOutcome, session: TapToPaySessionStatus) -> Bool {
        outcome == .activationFailed && session == .pendingActivation
    }

    /// Whether the code sheet still takes the answer to a request it made for `activationId`.
    ///
    /// - Parameter activationId: The ID the code was requested for.
    /// - Parameter sheetIsOpen: Whether the code sheet is showing now.
    /// - Parameter pendingActivationId: The session's activation ID while it is pending activation, otherwise `nil`.
    /// - Returns: `true` only while the sheet is open on a session still waiting for a code for that ID.
    static func sheetTakesAnswer(for activationId: String, sheetIsOpen: Bool, pendingActivationId: String?) -> Bool {
        sheetIsOpen && pendingActivationId == activationId
    }

    /// Whether `activationId` has already been acted on in some mode.
    ///
    /// - Parameter activationId: The session's activation ID.
    /// - Returns: `true` when a step has run for it.
    func hasHandled(_ activationId: String) -> Bool {
        handledId == activationId
    }
}

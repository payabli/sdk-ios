
/// Which half of the activation step happened.
///
/// Activation is two SDK calls. `sessionState` cannot tell them apart: both land
/// in `.error`, or `.refused` for a reason no setup repairs.
enum TapToPayActivationOutcome {
    case none
    case activationFailed
    /// The device has to be set up again: its attestation was revoked, its
    /// registration was replaced, or its key is gone. The way out is a fresh
    /// cold attestation, which is the enable step's job.
    case deviceSetupRequired
    case enableFailed
    /// This device is not waiting for a code, so the way on is the enable step,
    /// not another code. When the service said so, the session still reads
    /// `.pendingActivation` until an enable finishes.
    case setupAskedAgain
    case succeeded
}

/// The four steps of taking a contactless payment, in the order the SDK needs
/// them.
struct TapToPayFlowSteps {
    let token: FlowStep
    let enable: FlowStep
    let activation: FlowStep
    let charge: FlowStep

    /// The one control the screen offers, or none while the SDK is working.
    ///
    /// A step reports where it has got to; this says which control a person can
    /// press. They are separate because a step reports a failure it cannot
    /// retry: a refused activation leaves the session `.error`, and
    /// `activateDevice` throws `.invalidState` for anything but
    /// `.pendingActivation`, so the activation step shows the reason while
    /// recovery is the way forward.
    ///
    /// Recovery lives here for the same reason. It is not a step, and while it
    /// was a flag of its own it appeared beside a step still asking for
    /// something.
    let nextAction: TapToPayAction?

    /// Why recovery is on offer, which is what the section says out loud. Both
    /// reasons share one control, so the sentence is keyed on the reason.
    let recovery: TapToPayRecovery?

    /// The Tap to Pay screen's step 2, which holds the token check: the enable step,
    /// carrying the token step's status until that check is finished.
    var enableWithTokenCheck: FlowStep {
        guard !token.status.isFinished else { return enable }
        return FlowStep(title: enable.title, detail: enable.detail, status: token.status)
    }

    var all: [FlowStep] {
        [token, enable, activation, charge]
    }
}

/// What the screen is recovering from.
enum TapToPayRecovery {
    /// The session expired holding its attested identity.
    case sessionExpired
    /// The session errored. Some paths clear the attested identity and some keep it,
    /// and which ran is not knowable from outside, so recovery runs the setup that
    /// works for both.
    case sessionErrored
}

/// A control on the Tap to Pay screen.
enum TapToPayAction {
    case checkToken
    case enableTerminal
    case enterActivationCode
    /// Presents the platform's terms. Offered only at `.pendingTerms`, because that
    /// is the only state where presenting them changes anything.
    case presentTerms
    case charge
    /// `initialize`, the full setup. It re-uses a cached attestation and runs a
    /// cold one when there is none, so it is the way back from a session that
    /// still holds its attested identity and from one that has lost it.
    case reattest
}

/// What taking a contactless payment asks for.
enum TapToPaySteps {
    /// - Parameters:
    ///   - tokenCheck: what the token probe last said.
    ///   - session: where the terminal session has got to.
    ///   - outcome: what the last activation attempt did.
    static func forCharging(
        tokenCheck: TokenCheck,
        session: TapToPaySessionStatus,
        activation outcome: TapToPayActivationOutcome
    ) -> TapToPayFlowSteps {
        // States the session cannot reach without a successful authenticated
        // request. `.attestingDevice` is set before that request, and `.error` is
        // where a failing token provider lands.
        let sessionProvesBackend = switch session {
        case .fetchingConfig, .initializingReader, .ready, .charging, .pendingActivation, .pendingTerms, .reinitializing:
            true
        default:
            false
        }

        let token: StepStatus = {
            switch tokenCheck {
            // Before the outcome, or the step offers its button over a request
            // already in flight.
            case .checking: return .inProgress
            // The probe outranks the session, which says only that the backend
            // answered at some point in the past.
            case .unreachable: return .failed
            case .reachable: return .done
            case .notRun: return sessionProvesBackend ? .done : .current
            }
        }()

        let enable = enableStatus(token: token, session: session, outcome: outcome)

        let activation: StepStatus = {
            // Ordered. The outcome outlives the session it belongs to, so reading
            // it first lets a stale failure report itself while the sequence is
            // still on the step before.
            guard enable == .done else { return .blocked }
            // A session reports `.ready` for a device that was activated and for
            // one that never had to be. Only the caller can tell them apart.
            if outcome == .succeeded {
                return .done
            }
            if session == .ready || session.isCharging {
                return .notNeeded
            }
            // What is left is `.pendingActivation`, or the `.error` the step
            // before handed on because a refused activation put it there.
            return outcome == .activationFailed ? .failed : .current
        }()

        // From the step before.
        let charge = chargeStatus(activation: activation, session: session)

        // Only the first thing that wants attention is offered, and recovery waits
        // behind the token step, since it fetches config. Derived before
        // `nextAction`, which reads it, so control and sentence agree.
        let recovery = recoveryReason(token: token, session: session)

        let nextAction = nextControl(
            token: token, enable: enable, session: session, activation: activation,
            charge: charge, recovery: recovery
        )

        return TapToPayFlowSteps(
            token: FlowStep(
                title: "Reach the token backend",
                detail: "The SDK calls your backend for a fresh access token whenever it needs one.",
                status: token
            ),
            enable: FlowStep(
                title: "Enable the terminal",
                detail: "Attests the device, fetches the merchant config, and prepares the reader.",
                status: enable
            ),
            activation: FlowStep(
                title: "Activate the device",
                detail: session == .pendingActivation
                    ? "Activate the device with the code provided by the Paypoint Device Management dashboard."
                    : "Only when the backend registers the device as pending.",
                status: activation
            ),
            charge: FlowStep(
                title: "Charge a card",
                detail: "Presents Apple's Tap to Pay sheet. Hold a card to the top of the phone.",
                status: charge
            ),
            nextAction: nextAction,
            recovery: recovery
        )
    }

    /// What the screen is recovering from, derived before the control that reads
    /// it so the two cannot disagree about what went wrong.
    private static func recoveryReason(
        token: StepStatus,
        session: TapToPaySessionStatus
    ) -> TapToPayRecovery? {
        guard !token.isActionable, token.isFinished else { return nil }
        if session == .sessionExpired {
            return .sessionExpired
        }
        if session == .error {
            return .sessionErrored
        }
        return nil
    }

    /// The one control the screen offers, ordered like the steps: the first thing
    /// wanting attention is the only thing shown.
    private static func nextControl(
        token: StepStatus,
        enable: StepStatus,
        session: TapToPaySessionStatus,
        activation: StepStatus,
        charge: StepStatus,
        recovery: TapToPayRecovery?
    ) -> TapToPayAction? {
        if token.isActionable {
            return .checkToken
        }
        guard token.isFinished else { return nil }
        // `initialize` is the one way back, from an expired session and an errored one alike.
        if recovery != nil {
            return .reattest
        }
        // `.failed` as well as `.current`: an enable that failed is retried
        // from its own row, and this is the state a broken session does not
        // cover.
        if enable.isActionable {
            // The enable step is the one to act on for both waits, and what it offers differs: a
            // session waiting on terms wants them presented, not the setup run again.
            return session == .pendingTerms ? .presentTerms : .enableTerminal
        }
        guard enable.isFinished else { return nil }
        // `.failed` as well as `.current`, as with the enable step above: a
        // refused code leaves the session `.pendingActivation`, which is the
        // one state `activateDevice` accepts, so another code is the way on.
        if activation.isActionable {
            return .enterActivationCode
        }
        guard activation.isFinished else { return nil }
        return charge == .current ? .charge : nil
    }

    private static func chargeStatus(activation: StepStatus, session: TapToPaySessionStatus) -> StepStatus {
        guard activation.isFinished else { return .blocked }
        switch session {
        case .ready: return .current
        case .charging: return .inProgress
        default: return .blocked
        }
    }

    /// What the enable step offers, which is the one step that reads the session
    /// state directly. Its own function because the state model is what grows:
    /// every state the SDK adds lands here, and folding it into the sequence
    /// builder makes that growth everyone else's problem.
    private static func enableStatus(
        token: StepStatus,
        session: TapToPaySessionStatus,
        outcome: TapToPayActivationOutcome
    ) -> StepStatus {
        guard token.isFinished else { return .blocked }
        switch session {
        case .ready, .charging: return .done
        case .attestingDevice, .fetchingConfig, .initializingReader, .reinitializing: return .inProgress
        // Reaching activation means this step finished, unless the enable after
        // an activation failed (`/config` answering 403 again) or a code was
        // refused because the device is not waiting for one.
        case .pendingActivation:
            return outcome == .enableFailed || outcome == .setupAskedAgain ? .failed : .done
        // `activateDevice` calls markError when it is refused, so the session
        // reads `.error` for a failure that belongs to the step after this
        // one. Taking it here would block activation, which is where the
        // reason and the retry are rendered. Expiry is not activation's
        // doing, so a stale outcome does not move it.
        case .error: return outcome == .activationFailed ? .done : .failed
        // Nothing the setup does repairs it, so the step reports the reason and is
        // retried from its own row once someone has changed what it names.
        case .refused: return .failed
        case .sessionExpired: return .failed
        // The SDK marks every activation failure rather than resetting to `.idle`,
        // so this holds only for a session reset by other means; re-attesting is
        // still this step's own action.
        case .idle:
            return outcome == .deviceSetupRequired || outcome == .activationFailed
                ? .failed
                : .current
        // The reader is up and holding the token the sheet needs; what is
        // missing is a person accepting. That is this step's to resolve, the
        // way an activation code is the next step's.
        case .pendingTerms: return .current
        // A state this app does not name says nothing about whether the reader
        // came up, so the step stays the one to act on.
        case .unrecognised: return .current
        }
    }
}

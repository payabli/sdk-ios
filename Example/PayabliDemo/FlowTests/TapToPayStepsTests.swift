import PayabliSDKTapToPay
import XCTest

/// The Tap to Pay sequence, over every combination it can be asked for.
final class TapToPayStepsTests: XCTestCase {
    /// What the probe said, where the session is, and what activation did.
    private struct Combination: CustomStringConvertible {
        let tokenCheck: TokenCheck
        let session: TapToPaySessionStatus
        let outcome: TapToPayActivationOutcome

        var description: String {
            "token \(tokenCheck), session \(session.label), activation \(outcome)"
        }
    }

    private let everyCombination: [Combination] = {
        let checks: [TokenCheck] = [.notRun, .checking, .reachable, .unreachable]
        let outcomes: [TapToPayActivationOutcome] =
            [.none, .activationFailed, .deviceSetupRequired, .enableFailed, .setupAskedAgain, .succeeded]
        return checks.flatMap { check in
            everyTapToPayStatus.flatMap { session in
                outcomes.map { Combination(tokenCheck: check, session: session, outcome: $0) }
            }
        }
    }()

    private func steps(_ combination: Combination) -> TapToPayFlowSteps {
        TapToPaySteps.forCharging(
            tokenCheck: combination.tokenCheck,
            session: combination.session,
            activation: combination.outcome
        )
    }

    /// A state this app does not name leaves the enable step offering its action,
    /// which is what an unknown reader state means: nothing about whether it came
    /// up. Every state the SDK has today is named, which `StepStatusTests`
    /// asserts, so this is the only place the case is exercised.
    func testAnUnnamedStateLeavesTheEnableStepToAct() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable,
            session: .unrecognised(99),
            activation: .none
        )

        XCTAssertEqual(sequence.enable.status, .current)
    }

    /// A session waiting on terms offers to present them, not to run the setup again.
    ///
    /// The enable step is the one to act on for both waits, so the step alone does not say which
    /// control belongs there; the state does.
    func testASessionWaitingOnTermsOffersToPresentThem() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable,
            session: .pendingTerms,
            activation: .none
        )

        XCTAssertEqual(sequence.nextAction, .presentTerms)
        XCTAssertEqual(sequence.enable.status, .current)
    }

    /// A session waiting on terms proves the backend answered, so an unrun probe does not send the
    /// sequence back to the token step.
    ///
    /// Reaching `.pendingTerms` takes an attestation and a config request, exactly as
    /// `.pendingActivation` does. Left out of that set, the token step claims `.current` whenever the
    /// probe has not run and the screen offers the probe instead of the terms.
    func testWaitingOnTermsProvesTheBackendAnsweredEvenWithNoProbe() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .notRun,
            session: .pendingTerms,
            activation: .none
        )

        XCTAssertEqual(sequence.token.status, .done)
        XCTAssertEqual(sequence.nextAction, .presentTerms)
    }

    func testTheSpaceIsTheSizeItClaims() {
        // Derived from the same list the space is built over rather than written out, so a state
        // added to the SDK moves this with it instead of failing here for the wrong reason.
        XCTAssertEqual(everyCombination.count, 4 * everyTapToPayStatus.count * 6)
    }

    // MARK: - Invariants, over the whole space

    func testNoTwoStepsShowTheirControlsAtOnce() {
        for combination in everyCombination {
            let showing = steps(combination).all.filter(\.status.showsContent)
            XCTAssertLessThanOrEqual(
                showing.count, 1,
                "\(combination) renders \(showing.map(\.title))"
            )
        }
    }

    func testNoTwoStepsAskForSomethingAtOnce() {
        for combination in everyCombination {
            let actionable = steps(combination).all.filter(\.status.isActionable)
            XCTAssertLessThanOrEqual(
                actionable.count, 1,
                "\(combination) asks for \(actionable.map(\.title))"
            )
        }
    }

    func testAFailureIsNeverReportedByMoreThanOneStep() {
        for combination in everyCombination {
            let failed = steps(combination).all.filter { $0.status == .failed }
            XCTAssertLessThanOrEqual(
                failed.count, 1,
                "\(combination) reports \(failed.count) failures: \(failed.map(\.title))"
            )
        }
    }

    func testRecoveryIsGivenAReasonExactlyWhenItIsOffered() {
        for combination in everyCombination {
            let sequence = steps(combination)
            let offered = sequence.nextAction == .reattest
            XCTAssertEqual(
                sequence.recovery != nil, offered,
                "\(combination) offers \(String(describing: sequence.nextAction)) "
                    + "with reason \(String(describing: sequence.recovery))"
            )
        }
    }

    // MARK: - Each reason, one at a time

    func testAnExpiredSessionSaysItExpired() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable,
            session: .sessionExpired,
            activation: .none
        )
        XCTAssertEqual(sequence.recovery, .sessionExpired)
        XCTAssertEqual(sequence.nextAction, .reattest)
    }

    func testAnyOtherErrorRunsTheFullSetup() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable,
            session: .error,
            activation: .none
        )
        XCTAssertEqual(sequence.recovery, .sessionErrored)
        XCTAssertEqual(sequence.nextAction, .reattest)
    }

    func testAFailingTokenProbeOffersNoRecovery() {
        // Recovery sits behind the token step, which is the first thing to fix.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .unreachable,
            session: .sessionExpired,
            activation: .none
        )
        XCTAssertNil(sequence.recovery)
        XCTAssertEqual(sequence.nextAction, .checkToken)
    }

    func testEveryStepAfterAnUnfinishedOneIsBlocked() {
        for combination in everyCombination {
            let all = steps(combination).all
            guard let firstUnfinished = all.firstIndex(where: { !$0.status.isFinished }) else { continue }
            for step in all.dropFirst(firstUnfinished + 1) {
                XCTAssertEqual(
                    step.status, .blocked,
                    "\(combination) let \(step.title) run past \(all[firstUnfinished].title)"
                )
            }
        }
    }

    func testEveryStepSomeoneCanActOnShowsItsControls() {
        for combination in everyCombination {
            for step in steps(combination).all where step.status.isActionable {
                XCTAssertTrue(
                    step.status.showsContent,
                    "\(combination): \(step.title) asks for something it does not show"
                )
            }
        }
    }

    func testAChargeIsOfferedOnlyWhenEveryStepBeforeItHasFinished() {
        for combination in everyCombination {
            let sequence = steps(combination)
            guard sequence.charge.status.isActionable else { continue }
            XCTAssertTrue(sequence.token.status.isFinished, "\(combination) offered a charge")
            XCTAssertEqual(sequence.enable.status, .done, "\(combination) offered a charge")
            XCTAssertTrue(sequence.activation.status.isFinished, "\(combination) offered a charge")
            XCTAssertEqual(combination.session, .ready, "\(combination) offered a charge")
        }
    }

    func testTheActivationCodeIsOfferedOnlyWhereTheSDKAcceptsIt() {
        // `activateDevice` throws `.invalidState` for any session but
        // `.pendingActivation`.
        for combination in everyCombination
            where steps(combination).nextAction == .enterActivationCode
        {
            XCTAssertEqual(
                combination.session, .pendingActivation,
                "\(combination) offered the activation code"
            )
        }
    }

    func testAChargeIsOfferedOnlyByAReadyTerminal() {
        for combination in everyCombination where steps(combination).nextAction == .charge {
            XCTAssertEqual(combination.session, .ready, "\(combination) offered a charge")
        }
    }

    func testRecoveryWaitsForTheTokenStepLikeEverythingElse() {
        // Recovery re-runs config, which a backend known to be down cannot
        // answer, and offering it beside the probe's own retry is two next
        // actions again.
        for combination in everyCombination
            where steps(combination).nextAction == .reattest
        {
            let sequence = steps(combination)
            XCTAssertTrue(sequence.token.status.isFinished, "\(combination) offered recovery")
            XCTAssertTrue(
                combination.session == .error || combination.session == .sessionExpired,
                "\(combination) offered recovery"
            )
        }
    }

    func testAnErroredSessionIsOfferedTheFullSetup() {
        // Two paths clear the attested identity and mark the session `.error`:
        // a config 401, and a `generateAssertion` that fails on a DeviceCheck
        // error, which surfaces as `.activationFailed`. The full setup attests again.
        for combination in everyCombination where combination.session == .error {
            let sequence = steps(combination)
            // A failed probe holds the sequence, and one in flight offers
            // nothing at all.
            guard sequence.token.status.isFinished else { continue }
            XCTAssertEqual(sequence.nextAction, .reattest, "\(combination)")
        }
    }

    func testAFailedActivationIsOfferedTheFullSetup() {
        // A refused activation leaves the session `.error`, and recovery runs the
        // setup that works whether or not the identity survived.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .error, activation: .activationFailed
        )
        XCTAssertEqual(sequence.recovery, .sessionErrored)
        XCTAssertEqual(sequence.nextAction, .reattest)
    }

    func testAFailedProbeKeepsTheOnlyActionOnTheProbe() {
        for session in everyTapToPayStatus {
            let sequence = TapToPaySteps.forCharging(
                tokenCheck: .unreachable, session: session, activation: .activationFailed
            )
            XCTAssertEqual(
                sequence.nextAction, .checkToken,
                "session \(session.label) moved past a failed probe"
            )
        }
    }

    func testAnEnableThatFailedAfterActivationKeepsItsOwnStep() {
        // Activation succeeded and the enable that follows it did not. `/config`
        // answering 403 again leaves the session `.pendingActivation`, and the
        // reason is written to the enable step, which says so: "see step 2".
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .enableFailed
        )
        XCTAssertEqual(sequence.enable.status, .failed)
        XCTAssertTrue(sequence.enable.status.showsContent)
        XCTAssertEqual(sequence.activation.status, .blocked)
        XCTAssertEqual(sequence.nextAction, .enableTerminal)
    }

    func testACodeRefusedBecauseTheDeviceIsNotWaitingSendsTheSequenceBackToEnableUntilAnEnableFinishes() {
        // The session still reads `.pendingActivation` after the refusal, so the
        // recorded outcome is all that tells the enable step it is not finished.
        let refused = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .setupAskedAgain
        )
        XCTAssertEqual(refused.enable.status, .failed)
        XCTAssertTrue(refused.enable.status.showsContent)
        XCTAssertEqual(refused.nextAction, .enableTerminal)
        XCTAssertEqual(refused.activation.status, .blocked)

        // Enabling the terminal clears the outcome, which hands the sequence on.
        let enabled = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .none
        )
        XCTAssertEqual(enabled.enable.status, .done)
        XCTAssertEqual(enabled.nextAction, .enterActivationCode)
    }

    func testARecordedEnableFailureIsAnsweredByTheEnableStep() {
        for combination in everyCombination
            where combination.outcome == .enableFailed && steps(combination).token.status.isFinished
        {
            let sequence = steps(combination)
            guard sequence.enable.status.isFinished else { continue }
            XCTAssertNotEqual(
                combination.session, .pendingActivation,
                "\(combination) finished the enable step over a recorded enable failure"
            )
        }
    }

    func testAnActivationFailureAtIdleIsTheEnableStepsFailure() {
        // The SDK no longer resets to `.idle` on an activation failure; a session
        // that reads `.idle` anyway is sent back to the enable step.
        for outcome in [TapToPayActivationOutcome.deviceSetupRequired, .activationFailed] {
            let sequence = TapToPaySteps.forCharging(
                tokenCheck: .reachable, session: .idle, activation: outcome
            )
            XCTAssertEqual(sequence.enable.status, .failed, "\(outcome)")
            XCTAssertTrue(sequence.enable.status.showsContent, "\(outcome)")
            XCTAssertEqual(sequence.activation.status, .blocked, "\(outcome)")
            XCTAssertEqual(sequence.nextAction, .enableTerminal, "\(outcome)")
        }
    }

    func testNoCombinationShowsAFailureWithNothingToDo() {
        // A step that reports a failure and offers no control, with no recovery
        // either, is a screen a person cannot leave.
        for combination in everyCombination {
            let sequence = steps(combination)
            guard sequence.all.contains(where: { $0.status == .failed }) else { continue }
            XCTAssertNotNil(
                sequence.nextAction,
                "\(combination) reports a failure and offers nothing"
            )
        }
    }

    func testEveryStepSaysWhatItIs() {
        for combination in everyCombination {
            let all = steps(combination).all
            XCTAssertEqual(all.count, 4, "\(combination)")
            for step in all {
                XCTAssertFalse(step.title.isEmpty, "\(combination)")
                XCTAssertFalse(step.detail.isEmpty, "\(combination)")
            }
        }
    }

    // MARK: - The order, one point at a time

    func testAnUnprovenBackendKeepsTheSequenceOnTheProbe() {
        let sequence = TapToPaySteps.forCharging(tokenCheck: .notRun, session: .idle, activation: .none)
        XCTAssertEqual(sequence.token.status, .current)
        XCTAssertEqual(sequence.enable.status, .blocked)
    }

    func testAProbeInFlightIsTheAppWorkingNotThePerson() {
        let sequence = TapToPaySteps.forCharging(tokenCheck: .checking, session: .idle, activation: .none)
        XCTAssertEqual(sequence.token.status, .inProgress)
        XCTAssertFalse(sequence.token.status.isActionable)
    }

    func testAProvenBackendHandsTheSequenceToTheTerminal() {
        let sequence = TapToPaySteps.forCharging(tokenCheck: .reachable, session: .idle, activation: .none)
        XCTAssertEqual(sequence.token.status, .done)
        XCTAssertEqual(sequence.enable.status, .current)
    }

    func testStartingTheTerminalIsTheAppWaitingNotThePerson() {
        for session in [TapToPaySessionStatus.attestingDevice, .fetchingConfig, .initializingReader, .reinitializing] {
            let sequence = TapToPaySteps.forCharging(tokenCheck: .reachable, session: session, activation: .none)
            XCTAssertEqual(sequence.enable.status, .inProgress, "\(session.label)")
            XCTAssertFalse(sequence.enable.status.isActionable, "\(session.label)")
        }
    }

    func testASessionThatStoppedKeepsTheStepThatCanStartItAgain() {
        for session in [TapToPaySessionStatus.error, .sessionExpired] {
            let sequence = TapToPaySteps.forCharging(tokenCheck: .reachable, session: session, activation: .none)
            XCTAssertEqual(sequence.enable.status, .failed, "\(session.label)")
            XCTAssertTrue(sequence.enable.status.showsContent, "\(session.label)")
        }
    }

    func testADeviceAwaitingRegistrationIsAskedForACodeAndCannotChargeYet() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .none
        )
        XCTAssertEqual(sequence.enable.status, .done)
        XCTAssertEqual(sequence.activation.status, .current)
        XCTAssertEqual(sequence.charge.status, .blocked)
    }

    func testARefusedActivationIsReportedByTheActivationStepWhenTheSessionRecordsTheError() {
        // `activateDevice` calls markError on failure, so the session reads
        // `.error` while the step that failed is activation. Blaming the enable
        // step for it blocks activation, which is where the reason and the retry
        // are rendered.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .error, activation: .activationFailed
        )
        XCTAssertEqual(sequence.enable.status, .done)
        XCTAssertEqual(sequence.activation.status, .failed)
        XCTAssertTrue(sequence.activation.status.showsContent)
        XCTAssertEqual(sequence.charge.status, .blocked)
        // The reason shows; the full setup is the way forward.
        XCTAssertEqual(sequence.nextAction, .reattest)
    }

    func testNoRecordedActivationFailureIsAnsweredByAnEarlierStep() {
        for combination in everyCombination
            where combination.outcome == .activationFailed && combination.session == .error
        {
            let sequence = steps(combination)
            // A probe that failed legitimately holds the whole sequence.
            guard sequence.token.status.isFinished else { continue }
            XCTAssertEqual(
                sequence.activation.status, .failed,
                "\(combination) answered an activation failure somewhere else"
            )
            XCTAssertTrue(sequence.activation.status.showsContent, "\(combination)")
        }
    }

    func testAnExpiredSessionIsStillTheEnableStepsFailure() {
        // Session expiry is not activation's doing, so a stale outcome must not
        // move that failure onto the step after it.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .sessionExpired, activation: .activationFailed
        )
        XCTAssertEqual(sequence.enable.status, .failed)
        XCTAssertEqual(sequence.activation.status, .blocked)
    }

    func testARefusedActivationKeepsItsOwnStepAndBlocksTheCharge() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .activationFailed
        )
        XCTAssertEqual(sequence.activation.status, .failed)
        XCTAssertTrue(sequence.activation.status.showsContent)
        XCTAssertEqual(sequence.charge.status, .blocked)
        // The session is still the one state `activateDevice` accepts, so the
        // reason comes with another go rather than a dead end.
        XCTAssertEqual(sequence.nextAction, .enterActivationCode)
    }

    /// A reason no setup repairs is shown with a retry of the enable step, never a recovery that
    /// suggests setting up again repairs it.
    func testASessionRefusedForGoodIsNotOfferedTheFullSetup() {
        for reason in [PayabliTTPFailureReason.deviceIneligible, .configurationRejected, .sdkInternalError] {
            let session = TapToPaySessionStatus(.failed(reason: reason))
            XCTAssertEqual(session, .refused, "\(reason)")
            for outcome in [TapToPayActivationOutcome.none, .activationFailed] {
                let sequence = TapToPaySteps.forCharging(tokenCheck: .reachable, session: session, activation: outcome)
                XCTAssertNil(sequence.recovery, "\(reason) \(outcome)")
                XCTAssertEqual(sequence.enable.status, .failed, "\(reason) \(outcome)")
                XCTAssertEqual(sequence.nextAction, .enableTerminal, "\(reason) \(outcome)")
            }
        }
        for reason in [PayabliTTPFailureReason.deviceSetupRequired, .serviceUnavailable, .deviceKeyUnavailable] {
            XCTAssertEqual(TapToPaySessionStatus(.failed(reason: reason)), .error, "\(reason)")
        }
    }

    func testADeviceThatMustBeSetUpAgainIsOfferedAFreshAttestation() {
        // The session lands `.error`, and only a cold attestation repairs it.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .error, activation: .deviceSetupRequired
        )
        XCTAssertEqual(sequence.recovery, .sessionErrored)
        XCTAssertEqual(sequence.nextAction, .reattest)
    }

    func testARecordedActivationFailureStaysQuietUntilTheSequenceReachesActivation() {
        // Stale here: the terminal is starting, so the outcome describes a
        // session that is gone.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .attestingDevice, activation: .activationFailed
        )
        XCTAssertEqual(sequence.enable.status, .inProgress)
        XCTAssertEqual(sequence.activation.status, .blocked)
        XCTAssertNil(sequence.nextAction)
    }

    func testAnActivationThatSucceededReadsAsDoneNotAsOneThatNeverApplied() {
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .ready, activation: .succeeded
        )
        XCTAssertEqual(sequence.activation.status, .done)
    }

    func testATerminalThatNeverNeededActivationSaysSoRatherThanPretendingItIsDone() {
        let sequence = TapToPaySteps.forCharging(tokenCheck: .reachable, session: .ready, activation: .none)
        XCTAssertEqual(sequence.activation.status, .notNeeded)
        XCTAssertEqual(sequence.charge.status, .current)
    }

    func testAFailedProbeHoldsTheWholeSequenceEvenWithAReadyTerminal() {
        // Enable the terminal, then point the probe at a backend that is down.
        let sequence = TapToPaySteps.forCharging(
            tokenCheck: .unreachable, session: .ready, activation: .none
        )
        XCTAssertEqual(sequence.token.status, .failed)
        XCTAssertEqual(sequence.enable.status, .blocked)
        XCTAssertEqual(sequence.activation.status, .blocked)
        XCTAssertEqual(sequence.charge.status, .blocked)
    }

    func testTheActivationStepSaysWhereTheCodeComesFromOnlyWhenOneIsWanted() {
        let pending = TapToPaySteps.forCharging(
            tokenCheck: .reachable, session: .pendingActivation, activation: .none
        )
        let idle = TapToPaySteps.forCharging(tokenCheck: .reachable, session: .idle, activation: .none)
        XCTAssertTrue(pending.activation.detail.contains("Device Management"))
        XCTAssertNotEqual(idle.activation.detail, pending.activation.detail)
    }

    /// The screen's step 2 holds the token check, so until that check finishes the row reports it.
    func testStep2ReportsTheTokenCheckUntilItFinishes() {
        let unchecked = TapToPaySteps.forCharging(tokenCheck: .notRun, session: .idle, activation: .none)
        XCTAssertEqual(unchecked.enable.status, .blocked)
        XCTAssertEqual(unchecked.enableWithTokenCheck.status, .current)
        XCTAssertEqual(unchecked.enableWithTokenCheck.title, unchecked.enable.title)

        let checked = TapToPaySteps.forCharging(tokenCheck: .reachable, session: .idle, activation: .none)
        XCTAssertEqual(checked.enableWithTokenCheck.status, checked.enable.status)
    }

    /// A probe that fails after the terminal is up still shows on step 2: the probe outranks the session.
    func testAFailedProbeShowsOnStep2EvenWithTheTerminalReady() {
        let sequence = TapToPaySteps.forCharging(tokenCheck: .unreachable, session: .ready, activation: .none)

        XCTAssertEqual(sequence.enableWithTokenCheck.status, .failed)
    }
}

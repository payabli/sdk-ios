import XCTest

/// Which path the Tap to Pay screen takes for a pending activation, and when it takes it again.
final class PendingActivationPlanTests: XCTestCase {
    private var plan = PendingActivationPlan()

    private func step(
        _ activationId: String?,
        automatic: Bool,
        _ trigger: PendingActivationPlan.Trigger = .sessionChanged
    ) -> PendingActivationPlan.Step? {
        plan.step(pendingActivationId: activationId, activatesAutomatically: automatic, trigger: trigger)
    }

    func testNothingRunsWhileNoActivationIsPending() {
        XCTAssertNil(step(nil, automatic: true))
        XCTAssertNil(step(nil, automatic: false))
    }

    func testTheSwitchOnActivatesAutomatically() {
        XCTAssertEqual(step("id-1", automatic: true), .activateAutomatically(activationId: "id-1"))
    }

    func testTheSwitchOffReportsTheId() {
        XCTAssertEqual(step("id-1", automatic: false), .reportActivationId("id-1"))
    }

    func testTheAutomaticPathRunsOncePerIdWhateverTriggersIt() {
        _ = step("id-1", automatic: true)

        let triggers: [PendingActivationPlan.Trigger] = [.appeared, .sessionChanged, .operationEnded, .codeRequested]
        for trigger in triggers {
            XCTAssertNil(step("id-1", automatic: true, trigger), "\(trigger)")
        }
    }

    func testASuccessfulReportIsNotSentAgain() {
        _ = step("id-1", automatic: false)

        XCTAssertNil(step("id-1", automatic: false, .appeared))
        XCTAssertNil(step("id-1", automatic: false, .codeRequested))
    }

    func testANewIdIsActedOn() {
        _ = step("id-1", automatic: true)

        XCTAssertEqual(step("id-2", automatic: true), .activateAutomatically(activationId: "id-2"))
    }

    func testAFailedReportIsNotSentAgainWhenTheFailingOperationEnds() {
        _ = step("id-1", automatic: false)
        plan.reportFailed(for: "id-1")

        XCTAssertNil(step("id-1", automatic: false, .operationEnded))
    }

    func testAFailedReportIsSentAgainOnTheNextTriggerAndThenOnlyOnce() {
        _ = step("id-1", automatic: false)
        plan.reportFailed(for: "id-1")

        XCTAssertEqual(step("id-1", automatic: false, .codeRequested), .reportActivationId("id-1"))
        XCTAssertNil(step("id-1", automatic: false, .appeared))
    }

    func testAFailedReportForAnOlderIdIsNotSentAgain() {
        _ = step("id-1", automatic: false)
        plan.reportFailed(for: "id-1")
        _ = step("id-2", automatic: false)

        XCTAssertNil(step("id-2", automatic: false, .appeared))
    }

    func testTurningTheSwitchOffReportsTheSameId() {
        _ = step("id-1", automatic: true)

        XCTAssertEqual(step("id-1", automatic: false, .switchChanged), .reportActivationId("id-1"))
    }

    func testTurningTheSwitchOnActivatesTheSameIdOnce() {
        _ = step("id-1", automatic: false)

        XCTAssertEqual(step("id-1", automatic: true, .switchChanged), .activateAutomatically(activationId: "id-1"))
        XCTAssertNil(step("id-1", automatic: true, .operationEnded))
    }

    func testTheSwitchTurnedOffDuringTheFetchStopsTheAutomaticStepAndTheManualOneRuns() {
        let running = step("id-1", automatic: true)
        let automatic = PendingActivationPlan.Step.activateAutomatically(activationId: "id-1")
        XCTAssertEqual(running, automatic)

        XCTAssertFalse(PendingActivationPlan.isCurrent(automatic, pendingActivationId: "id-1", activatesAutomatically: false))
        XCTAssertEqual(step("id-1", automatic: false, .operationEnded), .reportActivationId("id-1"))
    }

    func testAStepIsCurrentOnlyForTheSamePendingIdAndMode() {
        let automatic = PendingActivationPlan.Step.activateAutomatically(activationId: "id-1")
        let report = PendingActivationPlan.Step.reportActivationId("id-1")

        XCTAssertTrue(PendingActivationPlan.isCurrent(automatic, pendingActivationId: "id-1", activatesAutomatically: true))
        XCTAssertFalse(PendingActivationPlan.isCurrent(automatic, pendingActivationId: "id-2", activatesAutomatically: true))
        XCTAssertFalse(PendingActivationPlan.isCurrent(automatic, pendingActivationId: nil, activatesAutomatically: true))
        XCTAssertTrue(PendingActivationPlan.isCurrent(report, pendingActivationId: "id-1", activatesAutomatically: false))
        XCTAssertFalse(PendingActivationPlan.isCurrent(report, pendingActivationId: "id-1", activatesAutomatically: true))
    }

    func testOnlyARefusedCodeOnAStillPendingSessionAsksForAnother() {
        XCTAssertTrue(PendingActivationPlan.asksForAnotherCode(after: .activationFailed, session: .pendingActivation))
        // An entry-point refusal records `.activationFailed` and moves the session off `.pendingActivation`.
        XCTAssertFalse(PendingActivationPlan.asksForAnotherCode(after: .activationFailed, session: .refused))
        XCTAssertFalse(PendingActivationPlan.asksForAnotherCode(after: .activationFailed, session: .error))
        XCTAssertFalse(PendingActivationPlan.asksForAnotherCode(after: .setupAskedAgain, session: .pendingActivation))
        XCTAssertFalse(PendingActivationPlan.asksForAnotherCode(after: .deviceSetupRequired, session: .error))
    }

    func testAnAnswerIsTakenOnlyByAnOpenSheetStillWaitingForThatId() {
        XCTAssertTrue(PendingActivationPlan.sheetTakesAnswer(for: "id-1", sheetIsOpen: true, pendingActivationId: "id-1"))
        XCTAssertFalse(PendingActivationPlan.sheetTakesAnswer(for: "id-1", sheetIsOpen: false, pendingActivationId: "id-1"))
        XCTAssertFalse(PendingActivationPlan.sheetTakesAnswer(for: "id-1", sheetIsOpen: true, pendingActivationId: "id-2"))
        XCTAssertFalse(PendingActivationPlan.sheetTakesAnswer(for: "id-1", sheetIsOpen: true, pendingActivationId: nil))
    }

    func testAnIdIsHandledOnceAStepHasRunForIt() {
        XCTAssertFalse(plan.hasHandled("id-1"))
        _ = step("id-1", automatic: true)

        XCTAssertTrue(plan.hasHandled("id-1"))
        XCTAssertFalse(plan.hasHandled("id-2"))
    }
}

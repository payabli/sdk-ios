@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import PayabliSDKTestUtils
import SwiftUI
import XCTest

/// A flow is drawn by one form at a time: a form that finds another still drawing once the update that brought
/// it in is applied is skipped, draws nothing and stays skipped while it is in the host's UI.
@MainActor
final class PayInFormLeaseTests: PayInFormLeaseTestCase {
    func testASecondFormOverADrawnFlowDrawsNothingCallsNothingAndReportsNothing() async throws {
        let transport = MockPaymentCaptureTransport(responseBody: "{}")
        let payIn = flow(transport)
        payIn.formLease.secondFormFound = {}
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let secondForm = form(second, callbacks)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: secondForm))
        renderUntil(in: secondHost) { second.isInert }

        fillCard(second)
        secondForm.submitForOutcome()
        renderUntil(in: secondHost, timeout: 0.5) { !callbacks.isEmpty }

        XCTAssertTrue(payIn.formLease.isHeld(by: first), "the first form keeps the flow")
        XCTAssertTrue(second.isInert)
        XCTAssertFalse(first.isInert)
        XCTAssertEqual(drawnHeight(in: secondHost), 0, "a skipped form draws nothing")
        XCTAssertGreaterThan(drawnHeight(in: firstHost), 0)
        XCTAssertTrue(callbacks.isEmpty, "a skipped form calls no callback")
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "a skipped form sends nothing")
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "only the form drawing the flow reports it")
    }

    func testASecondFormIsFoundOnceTheUpdateIsApplied() {
        let lease = PayInFormLease()
        let found = FoundCount()
        lease.secondFormFound = { found.times += 1 }
        let holder = Holder()
        XCTAssertTrue(lease.take(for: holder))
        let second = Holder()
        let seat = PayInFormSeat(form: second, lease: lease)

        seat.appear()
        XCTAssertEqual(found.times, 0, "the update that may remove the first form is not applied yet")
        settle()

        XCTAssertEqual(found.times, 1)
        XCTAssertTrue(seat.isSkipped)
        XCTAssertFalse(seat.holdsFlow)
        withExtendedLifetime(holder) {}
    }

    func testASkippedFormStaysSkippedAfterTheFirstLeaves() async throws {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }
        XCTAssertEqual(found.times, 1)

        firstHost.rootView = Shown(isShown: false, form: form(first, callbacks))
        renderUntil(in: secondHost, timeout: 0.5) { payIn.formLease.isHeld(by: second) }

        XCTAssertFalse(payIn.formLease.isHeld(by: first))
        XCTAssertFalse(payIn.formLease.isHeld(by: second), "the skipped form does not take the flow the first gave back")
        XCTAssertTrue(second.isInert)
        XCTAssertEqual(drawnHeight(in: secondHost), 0)
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "a skipped form reports nothing")
    }

    func testAFormTheHostRemovesAndShowsAgainIsANewFormAndDecidesAgain() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: publicForm(on: payIn)))
        renderUntil(in: host) { found.times == 1 }
        XCTAssertEqual(drawnHeight(in: host), 0)

        host.rootView = Shown(isShown: false, form: publicForm(on: payIn))
        firstHost.rootView = Shown(isShown: false, form: form(first, callbacks))
        renderUntil(in: firstHost) { !payIn.formLease.isHeld(by: first) }
        host.rootView = Shown(isShown: true, form: publicForm(on: payIn))
        renderUntil(in: host) { drawnHeight(in: host) > 0 }

        XCTAssertGreaterThan(drawnHeight(in: host), 0, "removed and shown again, it draws the free flow")
        XCTAssertEqual(found.times, 1)
    }

    func testASkippedFormAppearingAgainWithoutLeavingStaysSkipped() {
        let lease = PayInFormLease()
        let found = FoundCount()
        lease.secondFormFound = { found.times += 1 }
        let holder = Holder()
        XCTAssertTrue(lease.take(for: holder))
        let skipped = Holder()
        let seat = PayInFormSeat(form: skipped, lease: lease)
        seat.appear()
        settle()
        XCTAssertTrue(seat.isSkipped)

        lease.release(from: holder)
        seat.appear()
        settle()

        XCTAssertTrue(seat.isSkipped, "a second appear without leaving is not a new appearance")
        XCTAssertFalse(seat.holdsFlow)
        XCTAssertEqual(found.times, 1)
        withExtendedLifetime(holder) {}
    }

    func testASkippedFormThatLeavesAndAppearsWithTheFlowFreeStaysSkipped() {
        let lease = PayInFormLease()
        let found = FoundCount()
        lease.secondFormFound = { found.times += 1 }
        let holder = Holder()
        XCTAssertTrue(lease.take(for: holder))
        let skipped = Holder()
        let seat = PayInFormSeat(form: skipped, lease: lease)
        seat.appear()
        settle()
        XCTAssertTrue(seat.isSkipped)

        seat.leave()
        lease.release(from: holder)
        seat.appear()
        settle()

        XCTAssertTrue(seat.isSkipped, "covered and shown again is the same form")
        XCTAssertFalse(seat.holdsFlow)
        XCTAssertFalse(seat.maySubmit)
        XCTAssertEqual(found.times, 1)
        withExtendedLifetime(holder) {}
    }

    func testAFormThatLeavesGivesTheFlowBack() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let only = cardForm(on: payIn)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(only, LeaseCallbacks())))
        renderUntil(in: host) { payIn.formLease.isHeld(by: only) }

        host.rootView = Shown(isShown: false, form: form(only, LeaseCallbacks()))
        renderUntil(in: host) { !payIn.formLease.isHeld(by: only) }

        XCTAssertFalse(payIn.formLease.isHeld(by: only))
        XCTAssertTrue(payIn.formLease.take(for: Holder()), "the flow is free for the next form")
    }

    func testAFormHandedAFlowAnotherFormDrawsIsFoundAsASecondForm() {
        let drawn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        drawn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: drawn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { drawn.formLease.isHeld(by: first) }
        let second = cardForm(on: other)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { other.formLease.isHeld(by: second) }

        second.update(component: drawn, operation: second.operation, configuration: second.configuration, labels: second.labels)
        settle()

        XCTAssertFalse(other.formLease.isHeld(by: second), "the form gave its old flow back")
        XCTAssertTrue(drawn.formLease.isHeld(by: first))
        XCTAssertTrue(second.isInert)
        XCTAssertEqual(found.times, 1)
    }

    func testASkippedFormClosesItsExpiryWheel() {
        let drawn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        drawn.formLease.secondFormFound = {}
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: drawn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { drawn.formLease.isHeld(by: first) }
        let second = cardForm(on: other)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { other.formLease.isHeld(by: second) }
        second.isExpirationPickerPresented = true

        second.update(component: drawn, operation: second.operation, configuration: second.configuration, labels: second.labels)
        settle()

        XCTAssertTrue(second.isInert)
        XCTAssertFalse(second.isExpirationPickerPresented, "a skipped form draws nothing, its expiry wheel included")
    }

    func testAFormPushedOverAFormOfTheSameFlowIsASecondForm() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let root = cardForm(on: payIn)
        let pushed = cardForm(on: payIn)
        let navigation = Navigation(root: form(root, callbacks), pushed: form(pushed, callbacks))
        let host = PayInUIKitHostingSupport.host(navigation)
        renderUntil(in: host) { payIn.formLease.isHeld(by: root) }

        navigation.route.isPushed = true
        renderUntil(in: host, timeout: 3) { !payIn.formLease.isHeld(by: root) }

        XCTAssertEqual(found.times, 1, "the pushed form appeared while the root still drew the flow")
        XCTAssertTrue(pushed.isInert)
        XCTAssertFalse(payIn.formLease.isHeld(by: pushed), "it stays skipped once the root has left")
    }

    func testASkippedFormCoveredByAPushedScreenStaysSkippedWhenShownAgainWithTheFirstGone() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let skipped = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let covering = Covering(root: form(skipped, callbacks))
        let host = PayInUIKitHostingSupport.host(covering)
        renderUntil(in: host) { skipped.isInert }

        covering.route.isPushed = true
        renderUntil(in: host, timeout: 3) { screens(in: host) == 2 }
        firstHost.rootView = Shown(isShown: false, form: form(first, callbacks))
        renderUntil(in: firstHost) { !payIn.formLease.isHeld(by: first) }
        covering.route.isPushed = false
        renderUntil(in: host, timeout: 3) { screens(in: host) == 1 }
        renderUntil(in: host, timeout: 0.5) { payIn.formLease.isHeld(by: skipped) }

        XCTAssertEqual(screens(in: host), 1, "the covering screen was popped")

        XCTAssertFalse(payIn.formLease.isHeld(by: skipped), "shown again with the flow free, it is the same form")
        XCTAssertTrue(skipped.isInert)
        XCTAssertEqual(found.times, 1)
    }

    func testAHolderGoneWithoutLeavingFreesTheFlowForTheNextForm() throws {
        let lease = PayInFormLease()
        lease.secondFormFound = { XCTFail("a holder that is gone leaves no second form") }
        var holder: Holder? = Holder()
        XCTAssertTrue(try lease.take(for: XCTUnwrap(holder)))

        holder = nil
        let next = Holder()
        let seat = PayInFormSeat(form: next, lease: lease)
        seat.appear()

        XCTAssertTrue(seat.holdsFlow)
        XCTAssertFalse(seat.isSkipped)
    }

    func testASkippedFormTellsTheHostNoMethod() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        payIn.formLease.secondFormFound = {}
        let first = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, LeaseCallbacks())))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let callbacks = LeaseCallbacks()
        let second = PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card, .bankAccount])
        )
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }

        second.selectedMethod = .bankAccount
        firstHost.rootView = Shown(isShown: false, form: form(first, LeaseCallbacks()))
        renderUntil(in: secondHost, timeout: 0.5) { !callbacks.methods.isEmpty }

        XCTAssertEqual(callbacks.methods, [], "a skipped form tells the host nothing, also once the first has left")
    }

    func testAFormThatLeftSendsNothingUntilItAppearsAgain() {
        let lease = PayInFormLease()
        let form = Holder()
        let seat = PayInFormSeat(form: form, lease: lease)
        seat.appear()
        seat.leave()

        XCTAssertFalse(seat.maySubmit, "a form whose sheet started closing sends nothing")
        XCTAssertTrue(lease.isFree)

        seat.appear()
        XCTAssertTrue(seat.maySubmit)
    }

    func testAFormAppearingAfterASuccessDrawsNothing() async {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let completed = bankForm(on: payIn)
        let completedForm = form(completed, callbacks)
        let completedHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: completedForm))
        renderUntil(in: completedHost) { payIn.formLease.isHeld(by: completed) }

        completedForm.submitForOutcome()
        await waitUntil { callbacks.successes == 1 }
        XCTAssertTrue(payIn.formLease.isHeld(by: completed), "a success frees nothing")

        let next = bankForm(on: payIn)
        let nextHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(next, LeaseCallbacks())))
        renderUntil(in: nextHost) { next.isInert }

        XCTAssertTrue(next.isInert, "a form appearing after a success is a second form")
        XCTAssertEqual(found.times, 1)
        XCTAssertTrue(payIn.formLease.isHeld(by: completed))
        withExtendedLifetime(completedHost) {}
    }

    func testAFormShownFromOnCompletedDrawsNothing() async {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let completed = bankForm(on: payIn)
        let next = bankForm(on: payIn)
        callbacks.onSuccess = { next.appeared() }
        let completedForm = form(completed, callbacks)
        let completedHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: completedForm))
        renderUntil(in: completedHost) { payIn.formLease.isHeld(by: completed) }

        completedForm.submitForOutcome()
        await waitUntil { callbacks.successes == 1 }
        settle()

        XCTAssertTrue(next.isInert, "a form the host shows from onCompleted is a second form")
        XCTAssertEqual(found.times, 1)
        XCTAssertTrue(payIn.formLease.isHeld(by: completed))
        withExtendedLifetime(completedHost) {}
    }

    func testATapQueuedJustBeforeTheFormLeavesSendsNothing() async {
        let transport = MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody)
        let payIn = flow(transport)
        let callbacks = LeaseCallbacks()
        let leaving = bankForm(on: payIn)
        let leavingForm = form(leaving, callbacks)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: leavingForm))
        renderUntil(in: host) { payIn.formLease.isHeld(by: leaving) }

        leavingForm.submitForOutcome()
        leaving.closing()
        await waitUntil(timeout: 0.5) { !callbacks.isEmpty }

        let sent = await transport.requests
        XCTAssertEqual(sent.count, 0, "a submission that starts after the form left sends nothing")
        XCTAssertTrue(callbacks.isEmpty)
        withExtendedLifetime(host) {}
    }

    func testAFormAppearingAfterAFailedSubmissionIsSkipped() async {
        let payIn = flow(MockPaymentCaptureTransport(statusCode: 402, responseBody: Self.declineBody))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let failed = bankForm(on: payIn)
        let failedForm = form(failed, callbacks)
        let failedHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: failedForm))
        renderUntil(in: failedHost) { payIn.formLease.isHeld(by: failed) }

        failedForm.submitForOutcome()
        await waitUntil { callbacks.failures == 1 }
        XCTAssertEqual(callbacks.failures, 1)
        XCTAssertTrue(payIn.formLease.isHeld(by: failed), "a failed submission frees nothing")

        let next = bankForm(on: payIn)
        let nextHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(next, LeaseCallbacks())))
        renderUntil(in: nextHost) { next.isInert }

        XCTAssertTrue(next.isInert, "a form appearing after a failure is a second form")
        XCTAssertEqual(found.times, 1)
    }

    func testTheFirstFormKeepsTheFlowAndSendsTheNextPayment() async {
        let transport = MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody)
        let payIn = flow(transport)
        payIn.formLease.secondFormFound = { XCTFail("one form, no second") }
        let callbacks = LeaseCallbacks()
        let only = bankForm(on: payIn)
        let onlyForm = form(only, callbacks)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: onlyForm))
        renderUntil(in: host) { payIn.formLease.isHeld(by: only) }
        onlyForm.submitForOutcome()
        await waitUntil { callbacks.successes == 1 }
        XCTAssertTrue(payIn.formLease.isHeld(by: only), "the form keeps the flow after a success")

        fillBank(only)
        onlyForm.submitForOutcome()
        await waitUntil { callbacks.successes == 2 }

        XCTAssertEqual(callbacks.successes, 2, "the completed form sends the next payment")
        XCTAssertEqual(callbacks.failures, 0)
        let sent = await transport.requests
        XCTAssertEqual(sent.count, 2)
        let keys = Set(sent.compactMap { $0.headers[payabliIdempotencyKeyHeader] })
        XCTAssertEqual(keys.count, 2, "a new payment under a new key, not a resend")
        XCTAssertFalse(only.isInert)
    }

    func testTheSheetsFormGivesTheFlowBackAsTheSheetStartsClosing() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let presentation = SheetPresentation()
        presentation.isSheetPresented = true
        let closing = PayInSheetClosing()
        let host = PayInUIKitHostingSupport.host(SheetBody(payIn: payIn, presentation: presentation, closing: closing))
        renderUntil(in: host) { !isFree(payIn.formLease) }
        XCTAssertFalse(isFree(payIn.formLease), "the sheet's form draws the flow")

        closing.close()
        renderUntil(in: host) { isFree(payIn.formLease) }

        XCTAssertTrue(isFree(payIn.formLease), "the flow is free as the sheet starts closing, before its form leaves")
        XCTAssertGreaterThan(drawnHeight(in: host), 0, "the closing sheet still draws its form")
    }

    /// Whether no form holds the lease, asked without keeping it.
    private func isFree(_ lease: PayInFormLease) -> Bool {
        let asking = Holder()
        let free = lease.take(for: asking)
        lease.release(from: asking)
        return free
    }
}

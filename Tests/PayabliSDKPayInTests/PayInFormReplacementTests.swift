@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import PayabliSDKTestUtils
import SwiftUI
import XCTest

/// A form that finds its flow held decides once the update is applied: it takes a flow that update freed, and until it
/// decides it sends nothing, calls nothing and reports nothing.
@MainActor
final class PayInFormReplacementTests: PayInFormLeaseTestCase {
    func testAFormRebuiltWithANewIdOverTheSameFlowTakesItAndSubmits() async throws {
        try await assertReplacementTakesTheFlow(
            from: { Rebuilt(generation: 0, isStacked: false, form: $0) },
            to: { Rebuilt(generation: 1, isStacked: false, form: $0) }
        )
    }

    func testAFormSwappedForAnotherByAnIfElseOverTheSameFlowTakesItAndSubmits() async throws {
        try await assertReplacementTakesTheFlow(
            from: { Rebuilt(generation: 0, isStacked: true, form: $0) },
            to: { Rebuilt(generation: 0, isStacked: false, form: $0) }
        )
    }

    func testAFormHandedTheFlowOfAFormRemovedInTheSameUpdateTakesIt() {
        let drawn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        let found = countSecondForms(on: drawn, other)
        let host = PayInUIKitHostingSupport.host(TwoForms(first: publicForm(on: other), second: publicForm(on: drawn)))
        renderUntil(in: host) { !drawn.formLease.isFree && !other.formLease.isFree }

        host.rootView = TwoForms(first: publicForm(on: drawn), second: nil)
        renderUntil(in: host) { other.formLease.isFree }
        settle()

        XCTAssertEqual(found.times, 0)
        XCTAssertFalse(drawn.formLease.isFree, "the form handed the flow draws it")
        XCTAssertGreaterThan(drawnHeight(in: host), 0)
    }

    func testTwoFormsHandedEachOthersFlowInOneUpdateEachTakeIt() {
        let one = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let two = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        let found = countSecondForms(on: one, two)
        let first = cardForm(on: one)
        let second = cardForm(on: two)
        first.appeared()
        second.appeared()

        first.update(component: two, operation: first.operation, configuration: first.configuration, labels: first.labels)
        XCTAssertTrue(first.isUndecided)
        second.update(component: one, operation: second.operation, configuration: second.configuration, labels: second.labels)
        settle()

        XCTAssertTrue(two.formLease.isHeld(by: first))
        XCTAssertTrue(one.formLease.isHeld(by: second))
        XCTAssertFalse(first.isUndecided)
        XCTAssertEqual(found.times, 0)
    }

    func testAFormSwappedInAnAnimatedUpdateIsASecondForm() {
        let swap = swapInAnAnimatedUpdate(unanimated: false)

        XCTAssertEqual(swap.found, 1, "the replaced form is on screen until its transition ends")
        XCTAssertFalse(swap.replacingHolds)
    }

    func testAFormSwappedInAnAnimatedUpdateTakesTheFlowWhenTheViewAroundItIsNotAnimated() {
        let swap = swapInAnAnimatedUpdate(unanimated: true)

        XCTAssertEqual(swap.found, 0)
        XCTAssertTrue(swap.replacingHolds)
    }

    func testAFormThatLeavesBeforeItDecidesNeverTakesTheFlow() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = countSecondForms(on: payIn)
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let brief = cardForm(on: payIn)
        first.appeared()
        brief.appeared()
        brief.disappeared()
        first.disappeared()
        settle()

        XCTAssertTrue(payIn.formLease.isFree, "the form that left does not take the flow")
        XCTAssertFalse(brief.isInert)
        XCTAssertEqual(found.times, 0)

        let next = cardForm(on: payIn)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(next, callbacks)))
        renderUntil(in: host) { payIn.formLease.isHeld(by: next) }
        XCTAssertTrue(payIn.formLease.isHeld(by: next), "the next form to appear takes it")
    }

    func testAnUndecidedFormSendsNothingCallsNothingAndReportsNothing() async throws {
        let transport = MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody)
        let payIn = flow(transport)
        let found = countSecondForms(on: payIn)
        let callbacks = LeaseCallbacks()
        let first = bankForm(on: payIn)
        let undecided = bankForm(on: payIn)
        first.appeared()
        undecided.appeared()

        XCTAssertTrue(undecided.isUndecided)
        XCTAssertFalse(undecided.readyToSubmit())
        form(undecided, callbacks).submitForOutcome()
        settle()
        await waitUntil(timeout: 0.3) { !callbacks.isEmpty }

        XCTAssertEqual(found.times, 1)
        XCTAssertTrue(callbacks.isEmpty)
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty)
        let submitted = try await events(named: "form.submitted")
        XCTAssertTrue(submitted.isEmpty)
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "only the form drawing the flow reports it")
    }

    func testAMethodThatMovesWhileUndecidedIsToldOnceTheFormTakesTheFlow() {
        let (callbacks, _) = moveMethodWhileUndecided(firstLeaves: true)

        XCTAssertEqual(callbacks.methods, [.bankAccount])
    }

    func testAMethodThatMovesWhileUndecidedIsNeverToldWhenTheFormIsSkipped() {
        let (callbacks, second) = moveMethodWhileUndecided(firstLeaves: false)

        XCTAssertTrue(second.isInert)
        XCTAssertEqual(callbacks.methods, [])
    }

    // MARK: - Support

    /// Hosts a form, replaces it with another over the same flow in one update, and submits the one drawn.
    private func assertReplacementTakesTheFlow(
        from before: (PayabliPayInForm) -> Rebuilt,
        to after: (PayabliPayInForm) -> Rebuilt,
        line: UInt = #line
    ) async throws {
        let transport = MockPaymentCaptureTransport(responseBody: Self.approvedCaptureBody)
        let payIn = flow(transport)
        let found = countSecondForms(on: payIn)
        let callbacks = LeaseCallbacks()
        let replaced = bankForm(on: payIn)
        let replacing = bankForm(on: payIn)
        let host = PayInUIKitHostingSupport.host(before(form(replaced, LeaseCallbacks())))
        renderUntil(in: host) { payIn.formLease.isHeld(by: replaced) }

        let replacingForm = form(replacing, callbacks)
        host.rootView = after(replacingForm)
        renderUntil(in: host) { payIn.formLease.isHeld(by: replacing) || found.times > 0 }

        XCTAssertEqual(found.times, 0, "a form that replaces another is no second form", line: line)
        XCTAssertTrue(payIn.formLease.isHeld(by: replacing), line: line)
        XCTAssertGreaterThan(drawnHeight(in: host), 0, line: line)
        replacingForm.submitForOutcome()
        await waitUntil(timeout: 3) { callbacks.successes == 1 }
        XCTAssertEqual(callbacks.successes, 1, line: line)
        let sent = await transport.requests
        XCTAssertEqual(sent.count, 1, line: line)
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 2, "once for each form", line: line)
    }

    /// Swaps one form for another over the same flow inside `withAnimation`.
    ///
    /// - Parameter unanimated: whether the view around the forms takes the animation off.
    /// - Returns: how many second forms were found, and whether the new form holds the flow.
    private func swapInAnAnimatedUpdate(unanimated: Bool) -> (found: Int, replacingHolds: Bool) {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = countSecondForms(on: payIn)
        let replaced = cardForm(on: payIn)
        let replacing = cardForm(on: payIn)
        let swap = Swap()
        let host = PayInUIKitHostingSupport.host(Swapped(
            swap: swap,
            unanimated: unanimated,
            before: form(replaced, LeaseCallbacks()),
            after: form(replacing, LeaseCallbacks())
        ))
        renderUntil(in: host) { payIn.formLease.isHeld(by: replaced) }

        withAnimation(.linear(duration: 0.3)) { swap.isSwapped = true }
        renderUntil(in: host) { payIn.formLease.isHeld(by: replacing) || found.times > 0 }
        renderUntil(in: host) { !payIn.formLease.isHeld(by: replaced) }
        settle()
        return (found.times, payIn.formLease.isHeld(by: replacing))
    }

    /// Moves a form's method while it waits to decide, then lets it take the flow or be skipped.
    private func moveMethodWhileUndecided(firstLeaves: Bool) -> (LeaseCallbacks, PayabliPayInViewModel) {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        _ = countSecondForms(on: payIn)
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = PayabliPayInViewModel(
            component: payIn,
            operation: first.operation,
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card, .bankAccount])
        )
        let host = PayInUIKitHostingSupport.host(form(second, callbacks))
        renderUntil(in: host) { payIn.formLease.isHeld(by: second) }

        second.disappeared()
        first.appeared()
        second.appeared()
        second.selectedMethod = .bankAccount
        // Drawn before the decision, so the method's own change has passed when the form decides.
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertTrue(second.isUndecided)
        XCTAssertEqual(callbacks.methods, [], "an undecided form tells the host nothing")
        if firstLeaves {
            first.disappeared()
        }
        renderUntil(in: host, timeout: 0.5) { !callbacks.methods.isEmpty }
        return (callbacks, second)
    }
}

/// One form the host replaces in a single update, by a new identity or by an `if`/`else`.
private struct Rebuilt: View {
    let generation: Int
    let isStacked: Bool
    let form: PayabliPayInForm

    var body: some View {
        if isStacked {
            VStack { form }
        } else {
            form.id(generation)
        }
    }
}

/// Two forms on one screen, the second of which the host can remove.
private struct TwoForms: View {
    let first: PayabliPayInForm
    let second: PayabliPayInForm?

    var body: some View {
        VStack {
            first
            second
        }
    }
}

/// Whether the host swapped its form.
private final class Swap: ObservableObject {
    @Published var isSwapped = false
}

/// A form the host swaps for another with an `if`/`else`, animated unless the view around it takes the animation off.
private struct Swapped: View {
    @ObservedObject var swap: Swap
    let unanimated: Bool
    let before: PayabliPayInForm
    let after: PayabliPayInForm

    var body: some View {
        Group {
            if swap.isSwapped {
                after
            } else {
                before
            }
        }
        .transaction { transaction in
            if unanimated {
                transaction.animation = nil
            }
        }
    }
}

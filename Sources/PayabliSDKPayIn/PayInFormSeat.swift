import Foundation

/// One form's place at the lease of its flow: off screen, drawing it, waiting while another form draws it, or skipped.
///
/// A wait ends after the grace and any transition then running: the form takes the flow if free, else is skipped.
@MainActor
final class PayInFormSeat {
    private(set) var isShown = false
    /// Whether another form draws the flow, so this one takes no input and submits nothing.
    private(set) var isWaiting = false
    /// Whether another form still drew the flow when this one's wait ended, so it draws nothing until it leaves.
    private(set) var isSkipped = false
    /// Called when the form takes the flow, with the lease it took.
    var tookFlow: @MainActor (PayInFormLease) -> Void = { _ in }
    /// Called when the form's wait ends with another form still drawing the flow.
    var skipped: @MainActor () -> Void = {}

    private unowned let form: AnyObject
    private var lease: PayInFormLease
    private let whenTransitionEnds: @MainActor (_ then: @escaping @MainActor () -> Void) -> Bool
    private var waitNumber = 0
    private let givenBack = LeaseGivenBack()

    /// Creates the place of `form` at `lease`, off screen.
    ///
    /// - Parameters:
    ///   - form: the form, by identity: the lease records it as the holder.
    ///   - lease: the lease of the flow the form is handed.
    ///   - whenTransitionEnds: runs its argument once the form's screen has finished moving in or out, and returns
    ///     whether it is moving; `PayInFormTransition.whenRunningEnds(_:)` on screen.
    init(
        form: AnyObject,
        lease: PayInFormLease,
        whenTransitionEnds: @escaping @MainActor (_ then: @escaping @MainActor () -> Void) -> Bool = { _ in false }
    ) {
        self.form = form
        self.lease = lease
        self.whenTransitionEnds = whenTransitionEnds
    }

    var holdsFlow: Bool {
        lease.holder == ObjectIdentifier(form)
    }

    /// The form came on screen: it takes the flow when it is free, and waits otherwise.
    func appear() {
        isShown = true
        takeOrWait()
    }

    /// The form left the screen: it gives the flow back and stops waiting.
    func leave() {
        isShown = false
        isSkipped = false
        release()
        endWait()
    }

    /// The flow's holder changed: a waiting form takes the flow when it is free.
    func holderChanged() {
        guard isWaiting else { return }
        takeOrWait()
    }

    /// The form is handed another flow: it gives the old one back and, on screen, takes or waits for the new one.
    ///
    /// - Parameter newLease: the lease of the flow the form is handed now.
    func move(to newLease: PayInFormLease) {
        release()
        endWait()
        isSkipped = false
        lease = newLease
        takeOrWait()
    }

    private func takeOrWait() {
        guard isShown, !isSkipped, !holdsFlow else { return }
        if lease.take(for: form) {
            givenBack.lease = lease
            endWait()
            tookFlow(lease)
        } else if !isWaiting {
            startWait()
        }
    }

    private func startWait() {
        isWaiting = true
        waitNumber += 1
        checkAfterGrace(wait: waitNumber)
    }

    private func checkAfterGrace(wait: Int) {
        let lease = lease
        lease.afterGrace { [weak self] in
            guard let self, self.isWaiting, self.waitNumber == wait else { return }
            // A holder gone without leaving has freed the flow, which is not a second form.
            self.takeOrWait()
            guard self.isWaiting else { return }
            // A transition the payer holds, such as a swipe back, outlasts any grace; the form it brings in waits
            // until it ends, and the outgoing form leaves only then.
            let transitionRuns = self.whenTransitionEnds { [weak self] in
                self?.checkAfterGrace(wait: wait)
            }
            if !transitionRuns {
                self.endWait()
                self.isSkipped = true
                self.skipped()
                lease.secondFormFound()
            }
        }
    }

    private func endWait() {
        isWaiting = false
        waitNumber += 1
    }

    private func release() {
        lease.release(from: form)
        givenBack.lease = nil
    }
}

/// The lease a form holds, freed for the forms waiting on it when the form is gone without having left.
private final class LeaseGivenBack {
    var lease: PayInFormLease?

    deinit {
        guard let lease else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                lease.releaseIfGone()
            }
        }
    }
}

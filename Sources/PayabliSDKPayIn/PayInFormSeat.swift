import Foundation

/// One form's place at the lease of its flow: off screen, drawing it, or skipped.
///
/// The form holds the flow from its appearance until it leaves; a success does not free it. A form that appears while
/// another draws the flow decides once the update that brought it in is applied, so it takes the flow from a form that
/// update removed, and is otherwise skipped on that flow until it is handed another.
@MainActor
final class PayInFormSeat {
    private(set) var isShown = false
    /// Whether another form still had the flow once the update that brought this one in was applied, so it draws
    /// nothing while it is in the host's UI.
    private(set) var isSkipped = false
    /// Whether the form found its flow held and has neither taken it nor been skipped since: it sends and tells nothing.
    /// Leaving the screen settles nothing.
    private(set) var isUndecided = false
    /// Whether the form left the screen, or its sheet started closing, since it last appeared: a tap after it left sends nothing.
    private var hasLeft = false
    /// Called when the form takes the flow as it appears or is handed one.
    var tookFlow: @MainActor () -> Void = {}
    /// Called when a decision put off past the update that brought the form in is made.
    var decided: @MainActor () -> Void = {}
    /// The number of the decision asked for last; an older one is dropped.
    private var decision = 0

    private unowned let form: AnyObject
    private var lease: PayInFormLease

    /// Creates the place of `form` at `lease`, off screen.
    ///
    /// - Parameters:
    ///   - form: the form, by identity: the lease records it as the holder.
    ///   - lease: the lease of the flow the form is handed.
    init(form: AnyObject, lease: PayInFormLease) {
        self.form = form
        self.lease = lease
    }

    var holdsFlow: Bool {
        lease.isHeld(by: form)
    }

    /// The form came on screen: it takes the flow when it is free, and otherwise decides once the update is applied.
    func appear() {
        isShown = true
        hasLeft = false
        takeOrSkip()
    }

    /// Whether the form may send: it is on screen and holds the flow.
    var maySubmit: Bool {
        !hasLeft && isShown && !isSkipped && holdsFlow
    }

    /// The form left the screen: it gives the flow back, stays skipped if it was, and a tap sends nothing while it is off screen.
    func leave() {
        decision += 1
        isShown = false
        hasLeft = true
        lease.release(from: form)
    }

    /// The form is handed another flow: it gives the old one back and, on screen, decides on the new one as it does when
    /// it appears.
    ///
    /// - Parameter newLease: the lease of the flow the form is handed now.
    func move(to newLease: PayInFormLease) {
        lease.release(from: form)
        decision += 1
        isSkipped = false
        isUndecided = false
        lease = newLease
        takeOrSkip()
    }

    private func takeOrSkip() {
        guard isShown, !isSkipped, !holdsFlow else { return }
        decision += 1
        isUndecided = !lease.take(for: form)
        guard isUndecided else {
            tookFlow()
            return
        }
        let asked = decision
        // On the run loop, which also turns inside a block of the main queue, where another block of the queue waits.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.decide(asked) }
        }
    }

    /// Takes the flow when the applied update freed it, or skips the form.
    ///
    /// - Parameter asked: the decision this answers; one canceled since is dropped.
    private func decide(_ asked: Int) {
        guard asked == decision else { return }
        isUndecided = false
        if lease.take(for: form) {
            tookFlow()
        } else {
            isSkipped = true
            lease.secondFormFound()
        }
        decided()
    }
}

import Foundation

/// One form's place at the lease of its flow: off screen, drawing it, or skipped.
///
/// The form holds the flow from its appearance until it leaves; a success does not free it. A form that appears while
/// another draws the flow is skipped on that flow until it is handed another: covered and shown again, it is the same form.
@MainActor
final class PayInFormSeat {
    private(set) var isShown = false
    /// Whether another form had the flow when this one appeared, so it draws nothing while it is in the host's UI.
    private(set) var isSkipped = false
    /// Whether the form left the screen, or its sheet started closing, since it last appeared: a tap after it left sends nothing.
    private var hasLeft = false
    /// Called when the form takes the flow as it appears or is handed one.
    var tookFlow: @MainActor () -> Void = {}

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

    /// The form came on screen: it takes the flow when it is free, and is skipped otherwise.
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
        isShown = false
        hasLeft = true
        lease.release(from: form)
    }

    /// The form is handed another flow: it gives the old one back and, on screen, takes the new one or is skipped.
    ///
    /// - Parameter newLease: the lease of the flow the form is handed now.
    func move(to newLease: PayInFormLease) {
        lease.release(from: form)
        isSkipped = false
        lease = newLease
        takeOrSkip()
    }

    private func takeOrSkip() {
        guard isShown, !isSkipped, !holdsFlow else { return }
        if lease.take(for: form) {
            tookFlow()
        } else {
            isSkipped = true
            lease.secondFormFound()
        }
    }
}

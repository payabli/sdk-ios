import Foundation

/// One form's place at the lease of its flow: off screen, drawing it, or skipped.
///
/// The form takes the flow when it appears, or is skipped at once when another form draws it, and stays skipped until
/// it leaves the screen. A success gives the flow back while the form stays drawn, and its next submission takes the
/// flow back, or skips the form when another form has taken it.
@MainActor
final class PayInFormSeat {
    private(set) var isShown = false
    /// Whether another form had the flow when this one appeared or submitted, so it draws nothing until it leaves.
    private(set) var isSkipped = false
    /// Whether the form left the screen, or its sheet started closing, since it last appeared: it sends nothing.
    private var hasLeft = false
    /// Called when the form takes the flow as it appears or is handed one, not when it takes it back to submit.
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

    /// Whether the form may drop the values its method has no box for: it holds the flow, or no form does.
    var mayDropHiddenValues: Bool {
        holdsFlow || lease.isFree
    }

    /// The form came on screen: it takes the flow when it is free, and is skipped otherwise.
    func appear() {
        isShown = true
        hasLeft = false
        takeOrSkip()
    }

    /// The form's submission succeeded: it gives the flow back and stays drawn.
    func complete() {
        lease.release(from: form)
    }

    /// The form is about to submit: it takes the flow back when it gave it up on a success and the flow is free, and is
    /// skipped when another form has taken it.
    ///
    /// - Returns: whether the form may send; never once it has left.
    func takeToSubmit() -> Bool {
        guard !hasLeft else { return false }
        guard isShown, !isSkipped, !holdsFlow else { return !isSkipped }
        if lease.take(for: form) {
            return true
        }
        isSkipped = true
        return false
    }

    /// The form left the screen: it gives the flow back, is no longer skipped, and sends nothing until it appears again.
    func leave() {
        isShown = false
        hasLeft = true
        isSkipped = false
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

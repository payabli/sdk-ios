import Foundation

/// One form's place at the lease of its flow: off screen, drawing it, or skipped.
///
/// The form takes the flow when it appears, or is skipped at once when another form draws it, and stays skipped until
/// it leaves the screen.
@MainActor
final class PayInFormSeat {
    private(set) var isShown = false
    /// Whether another form drew the flow when this one appeared, so it draws nothing until it leaves.
    private(set) var isSkipped = false
    /// Called when the form takes the flow.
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
        takeOrSkip()
    }

    /// The form left the screen: it gives the flow back and is no longer skipped.
    func leave() {
        isShown = false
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

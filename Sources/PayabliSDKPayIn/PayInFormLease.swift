import Combine
import Foundation

/// Which form draws a flow: one at a time, taken when it appears and given back when it leaves.
///
/// A second form over a drawn flow stops a debug build; otherwise it waits, inert, until the first leaves.
@MainActor
final class PayInFormLease: ObservableObject {
    @Published private(set) var holder: ObjectIdentifier?
    /// Weak, so a holder that is gone without leaving frees the flow for the next form.
    private weak var holding: AnyObject?

    /// Called for a form still waiting after `secondFormGrace`; tests replace it to count instead of stopping.
    var secondFormFound: @MainActor () -> Void = {
        assertionFailure(
            "One PayabliPayIn is drawn by two PayabliPayInForms. A flow is drawn by one form at a time; give each form its own."
        )
    }

    /// Longer than a navigation transition, in which the incoming form appears before the outgoing one leaves.
    var secondFormGrace: TimeInterval = 2

    /// Runs a waiting form's check once `secondFormGrace` has passed; tests replace it to run the check when they choose.
    var afterGrace: @MainActor (_ check: @escaping @MainActor () -> Void) -> Void

    init() {
        afterGrace = { _ in }
        afterGrace = { [unowned self] check in
            DispatchQueue.main.asyncAfter(deadline: .now() + self.secondFormGrace) {
                MainActor.assumeIsolated(check)
            }
        }
    }

    /// Takes the lease for `form` when no other form holds it.
    ///
    /// - Parameter form: the form asking.
    /// - Returns: whether `form` holds the lease afterwards.
    func take(for form: AnyObject) -> Bool {
        if holding == nil {
            holding = form
            holder = ObjectIdentifier(form)
        }
        return holding === form
    }

    /// Gives the lease back when `form` holds it.
    ///
    /// - Parameter form: the form leaving.
    func release(from form: AnyObject) {
        if holding === form {
            holding = nil
            holder = nil
        }
    }

    /// Frees the lease when its holder is gone without having left, so the forms waiting on it can take it.
    func releaseIfGone() {
        if holding == nil, holder != nil {
            holder = nil
        }
    }
}

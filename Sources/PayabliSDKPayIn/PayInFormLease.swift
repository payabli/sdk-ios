import Foundation

/// Which form draws a flow: one at a time, taken when it appears and given back when it leaves or its submission
/// succeeds.
///
/// A form that appears while another draws the flow is a second form, decided at once: it draws nothing, and a debug
/// build stops.
@MainActor
final class PayInFormLease {
    /// Weak, so a holder that is gone without leaving frees the flow for the next form that appears.
    private weak var holding: AnyObject?

    /// Called when a second form appears; tests replace it to count instead of stopping.
    var secondFormFound: @MainActor () -> Void = {
        assertionFailure(
            "One PayabliPayIn is drawn by two PayabliPayInForms. A flow is drawn by one form at a time; give each form its own."
        )
    }

    /// Takes the lease for `form` when no other form holds it.
    ///
    /// - Parameter form: the form asking.
    /// - Returns: whether `form` holds the lease afterwards.
    func take(for form: AnyObject) -> Bool {
        if holding == nil {
            holding = form
        }
        return holding === form
    }

    /// Whether `form` holds the lease.
    ///
    /// - Parameter form: the form asking.
    /// - Returns: whether it is the holder.
    func isHeld(by form: AnyObject) -> Bool {
        holding === form
    }

    /// Whether no form holds the lease.
    var isFree: Bool {
        holding == nil
    }

    /// Gives the lease back when `form` holds it.
    ///
    /// - Parameter form: the form leaving.
    func release(from form: AnyObject) {
        if holding === form {
            holding = nil
        }
    }
}

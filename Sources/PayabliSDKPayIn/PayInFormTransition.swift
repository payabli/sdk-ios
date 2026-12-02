import SwiftUI
import UIKit

/// Whether the screen a form is on is moving in or out: a navigation push or pop, or a sheet presented or dismissed.
///
/// SwiftUI does not say when a transition ends, and an interactive one lasts as long as the payer holds the gesture,
/// so this reads the UIKit transition the form's view is in.
@MainActor
final class PayInFormTransition {
    fileprivate weak var anchor: UIView?

    /// Runs `then` once the transition the form's screen is in has ended, completed or cancelled.
    ///
    /// - Parameter then: what runs when the transition ends.
    /// - Returns: whether a transition is in progress; when it is not, `then` is not called.
    func whenRunningEnds(_ then: @escaping @MainActor () -> Void) -> Bool {
        guard let coordinator = anchor.flatMap(Self.viewController(of:))?.transitionCoordinator else { return false }
        return coordinator.animate(alongsideTransition: nil) { _ in
            MainActor.assumeIsolated(then)
        }
    }

    private static func viewController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let controller = next as? UIViewController {
                return controller
            }
            responder = next
        }
        return nil
    }
}

/// An empty view placed behind the form, through which `PayInFormTransition` finds the form's view controller.
struct PayInFormTransitionAnchor: UIViewRepresentable {
    let transition: PayInFormTransition

    func makeUIView(context _: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        transition.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context _: Context) {
        transition.anchor = view
    }
}

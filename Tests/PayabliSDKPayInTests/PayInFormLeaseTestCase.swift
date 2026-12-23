@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import PayabliSDKTestUtils
import SwiftUI
import XCTest

/// What the tests of a flow's one form share: flows, forms, what they called and a bounded main loop.
@MainActor
class PayInFormLeaseTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    let recorder = InMemoryTelemetryTransport()
    var telemetry: TelemetryClient?

    func countSecondForms(on flows: PayabliPayIn...) -> FoundCount {
        let found = FoundCount()
        for payIn in flows {
            payIn.formLease.secondFormFound = { found.times += 1 }
        }
        return found
    }

    /// Turns the main run loop so a decision put off past the current update is made.
    func settle() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    func bankForm(on payIn: PayabliPayIn) -> PayabliPayInViewModel {
        let viewModel = PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.bankAccount], defaultMethod: .bankAccount)
        )
        fillBank(viewModel)
        return viewModel
    }

    func fillBank(_ viewModel: PayabliPayInViewModel) {
        viewModel.accountHolder = "Jane Doe"
        viewModel.routingNumber = "123456780"
        viewModel.accountNumber = "1111111111111"
    }

    static let approvedCaptureBody = """
    {
      "code": "A0000",
      "reason": "Approved",
      "explanation": "Approved by card network or card issuer.",
      "action": "No action required.",
      "data": {
        "paymentTransId": "3040-transaction",
        "gatewayTransId": "gateway-transaction",
        "orderId": "order-123",
        "method": "ach",
        "transStatus": 1,
        "paypointId": 3040,
        "totalAmount": 12.34,
        "netAmount": 12.34,
        "feeAmount": 0,
        "settlementStatus": 0,
        "operation": "Sale",
        "source": "api",
        "token": null
      },
      "token": null
    }
    """

    static let declineBody = """
    {
      "code": "D0200",
      "reason": "Insufficient Funds",
      "explanation": "The card issuer declined the transaction.",
      "action": "Ask for a different payment method.",
      "data": null,
      "token": null
    }
    """

    func flow(_ transport: any PayabliTransport) -> PayabliPayIn {
        let telemetry = TelemetryClient(
            configuration: .init(entry: "entry", environment: "sandbox"),
            transport: recorder,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            lifecycle: ManualAppLifecycle(),
            deviceId: { nil },
            queued: []
        )
        self.telemetry = telemetry
        TelemetryRecorders.install(telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        return PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)
    }

    func cardForm(on payIn: PayabliPayIn) -> PayabliPayInViewModel {
        PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card])
        )
    }

    /// A card form built the way a host builds one, owning its own state.
    func publicForm(on payIn: PayabliPayIn) -> PayabliPayInForm {
        PayabliPayInForm(
            payIn: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card]),
            onCompleted: { _ in },
            onFailed: { _ in },
            onMethodChanged: { _ in }
        )
    }

    func form(_ viewModel: PayabliPayInViewModel, _ callbacks: LeaseCallbacks) -> PayabliPayInForm {
        PayabliPayInForm(
            viewModel: viewModel,
            onCompleted: { _ in
                callbacks.successes += 1
                callbacks.onSuccess()
            },
            onFailed: { _ in callbacks.failures += 1 },
            onMethodChanged: { callbacks.methods.append($0) }
        )
    }

    func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = "Jane Doe"
        viewModel.cardNumber = "4111111111111111"
        viewModel.cardExpiration = "02/30"
        viewModel.cardCvv = "123"
        viewModel.cardZip = "33139"
    }

    func events(named name: String) async throws -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await telemetry?.flush()
        return await recorder.batches.joined().filter { $0.event == name }
    }

    /// The screens on the navigation stack the host draws, or 0 when it draws none.
    func screens(in host: UIViewController) -> Int {
        if let navigation = host as? UINavigationController {
            return navigation.viewControllers.count
        }
        return host.children.lazy.map { self.screens(in: $0) }.first { $0 > 0 } ?? 0
    }

    /// The height the hosted view takes, without the window's safe area.
    func drawnHeight(in host: UIHostingController<some View>) -> CGFloat {
        let insets = host.view.safeAreaInsets
        return host.sizeThatFits(in: CGSize(width: 390, height: 2000)).height - insets.top - insets.bottom
    }

    /// Suspends, bounded, until the condition holds or the timeout does, so the task a submission runs can finish.
    @nonobjc func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Runs the main loop, bounded, until the condition holds or the timeout does.
    func renderUntil(
        in host: UIHostingController<some View>,
        timeout: TimeInterval = 10,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            host.view.setNeedsLayout()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }
}

/// A form a test can take off the screen.
struct Shown: View {
    let isShown: Bool
    let form: PayabliPayInForm

    var body: some View {
        if isShown {
            form
        }
    }
}

/// Whether the sheet is presented.
final class SheetPresentation: ObservableObject {
    @Published var isSheetPresented = false
}

/// The sheet's own content, kept on screen as it is while the sheet closes, told it is closing by `closing` as the
/// presenting view tells it.
struct SheetBody: View {
    let payIn: PayabliPayIn
    @ObservedObject var presentation: SheetPresentation
    let closing: PayInSheetClosing

    var body: some View {
        PayabliPayInSheetContent(
            isPresented: $presentation.isSheetPresented,
            payIn: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card]),
            labels: PayabliPayInFormLabels(),
            sheetConfiguration: PayabliPayInSheetConfiguration(),
            style: nil,
            onCompleted: { _ in },
            onFailed: { _ in },
            onMethodChanged: { _ in },
            closing: closing
        )
    }
}

/// Notes the callbacks the forms under test made.
final class LeaseCallbacks {
    var methods: [PayabliPayInMethodType] = []
    var successes = 0
    var failures = 0
    var onSuccess: @MainActor () -> Void = {}

    var isEmpty: Bool {
        methods.isEmpty && successes == 0 && failures == 0
    }
}

/// Counts the second forms a lease found.
final class FoundCount {
    var times = 0
}

/// A form, by identity only.
final class Holder {}

/// Whether the second screen is pushed.
final class Route: ObservableObject {
    @Published var isPushed = false
}

/// A form on a root screen, and a screen with no form pushed over it.
struct Covering: View {
    let root: PayabliPayInForm
    @ObservedObject var route = Route()

    var body: some View {
        NavigationStack {
            root.navigationDestination(isPresented: $route.isPushed) { Text("Covering") }
        }
    }
}

/// A form on a root screen and another pushed over it.
struct Navigation: View {
    let root: PayabliPayInForm
    let pushed: PayabliPayInForm
    @ObservedObject var route = Route()

    var body: some View {
        NavigationStack {
            root.navigationDestination(isPresented: $route.isPushed) { pushed }
        }
    }
}

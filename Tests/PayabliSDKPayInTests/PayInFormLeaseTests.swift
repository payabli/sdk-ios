@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import SwiftUI
import XCTest

/// A flow is drawn by one form at a time: a second form over it waits, inert and silent, and takes the flow once the
/// first leaves.
@MainActor
final class PayInFormLeaseTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let recorder = LeaseEventRecorder()
    private var telemetry: TelemetryClient?

    func testASecondFormOverADrawnFlowIsInertCallsNothingAndReportsNothing() async throws {
        let transport = MockPaymentCaptureTransport(responseBody: "{}")
        let payIn = flow(transport)
        payIn.formLease.secondFormFound = {}
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.holder == ObjectIdentifier(first) }
        let secondForm = form(second, callbacks)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: secondForm))
        renderUntil(in: secondHost) { second.isInert }

        fillCard(second)
        secondForm.submitForOutcome()
        renderUntil(in: secondHost, timeout: 0.5) { !callbacks.isEmpty }

        XCTAssertEqual(payIn.formLease.holder, ObjectIdentifier(first), "the first form keeps the flow")
        XCTAssertTrue(second.isInert)
        XCTAssertFalse(first.isInert)
        XCTAssertTrue(callbacks.isEmpty, "an inert form calls no callback")
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "an inert form sends nothing")
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "only the form drawing the flow reports it")
    }

    func testTheWaitingFormTakesTheFlowOnceTheFirstLeaves() async throws {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        payIn.formLease.secondFormFound = {}
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.holder == ObjectIdentifier(first) }
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }

        firstHost.rootView = Shown(isShown: false, form: form(first, callbacks))
        renderUntil(in: secondHost) { payIn.formLease.holder == ObjectIdentifier(second) }

        XCTAssertEqual(payIn.formLease.holder, ObjectIdentifier(second))
        XCTAssertFalse(second.isInert, "the form that waited can submit")
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 2, "the waiting form reports itself once it draws the flow")
    }

    func testAFormThatLeavesGivesTheFlowBack() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let only = cardForm(on: payIn)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(only, LeaseCallbacks())))
        renderUntil(in: host) { payIn.formLease.holder != nil }

        host.rootView = Shown(isShown: false, form: form(only, LeaseCallbacks()))
        renderUntil(in: host) { payIn.formLease.holder == nil }

        XCTAssertNil(payIn.formLease.holder)
    }

    func testAFormStillWaitingAfterTheGraceIsFoundAsASecondForm() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        payIn.formLease.secondFormGrace = 0.1
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.holder == ObjectIdentifier(first) }

        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(cardForm(on: payIn), callbacks)))
        renderUntil(in: secondHost) { found.times > 0 }

        XCTAssertEqual(found.times, 1)
    }

    func testAFormHandedAFlowAnotherFormDrawsIsFoundAsASecondForm() {
        let drawn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        drawn.formLease.secondFormFound = { found.times += 1 }
        drawn.formLease.secondFormGrace = 0.1
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: drawn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { drawn.formLease.holder == ObjectIdentifier(first) }
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: publicForm(on: other, callbacks)))
        renderUntil(in: secondHost) { other.formLease.holder != nil }

        secondHost.rootView = Shown(isShown: true, form: publicForm(on: drawn, callbacks))
        renderUntil(in: secondHost) { found.times > 0 }

        XCTAssertNil(other.formLease.holder, "the form gave its old flow back")
        XCTAssertEqual(drawn.formLease.holder, ObjectIdentifier(first))
        XCTAssertEqual(found.times, 1)
    }

    func testAPushAndAPopOverOneFlowFindNoSecondForm() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let root = cardForm(on: payIn)
        let pushed = cardForm(on: payIn)
        let navigation = Navigation(root: form(root, callbacks), pushed: form(pushed, callbacks))
        let host = PayInUIKitHostingSupport.host(navigation)
        renderUntil(in: host) { payIn.formLease.holder == ObjectIdentifier(root) }

        navigation.route.isPushed = true
        renderUntil(in: host, timeout: 3) { payIn.formLease.holder == ObjectIdentifier(pushed) }
        XCTAssertEqual(payIn.formLease.holder, ObjectIdentifier(pushed), "the pushed form draws the flow once the root leaves")
        navigation.route.isPushed = false
        renderUntil(in: host, timeout: 3) { payIn.formLease.holder == ObjectIdentifier(root) }
        renderUntil(in: host, timeout: payIn.formLease.secondFormGrace + 0.5) { found.times > 0 }

        XCTAssertEqual(payIn.formLease.holder, ObjectIdentifier(root))
        XCTAssertEqual(found.times, 0, "a navigation transition is not a second form")
    }

    func testAMethodMovedWhileWaitingIsToldOnceTheFormDrawsTheFlow() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        payIn.formLease.secondFormFound = {}
        let first = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, LeaseCallbacks())))
        renderUntil(in: firstHost) { payIn.formLease.holder == ObjectIdentifier(first) }
        let callbacks = LeaseCallbacks()
        let second = PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card, .bankAccount])
        )
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }

        second.selectedMethod = .bankAccount
        renderUntil(in: secondHost, timeout: 0.3) { !callbacks.methods.isEmpty }
        XCTAssertEqual(callbacks.methods, [], "a waiting form tells the host nothing")
        firstHost.rootView = Shown(isShown: false, form: form(first, LeaseCallbacks()))
        renderUntil(in: secondHost) { !callbacks.methods.isEmpty }

        XCTAssertEqual(callbacks.methods, [.bankAccount])
    }

    // MARK: - Support

    private func flow(_ transport: any PayabliTransport) -> PayabliPayIn {
        let telemetry = TelemetryClient(
            configuration: .init(entry: "entry", environment: "sandbox"),
            transport: recorder,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            lifecycle: NoBackgrounding(),
            deviceId: { nil },
            queued: []
        )
        self.telemetry = telemetry
        TelemetryRecorders.install(telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        return PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: transport)
    }

    private func cardForm(on payIn: PayabliPayIn) -> PayabliPayInViewModel {
        PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34)
            )),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card])
        )
    }

    private func form(_ viewModel: PayabliPayInViewModel, _ callbacks: LeaseCallbacks) -> PayabliPayInForm {
        PayabliPayInForm(
            viewModel: viewModel,
            onCompleted: { _ in callbacks.outcomes += 1 },
            onFailed: { _ in callbacks.outcomes += 1 },
            onMethodChanged: { callbacks.methods.append($0) }
        )
    }

    private func publicForm(on payIn: PayabliPayIn, _ callbacks: LeaseCallbacks) -> PayabliPayInForm {
        PayabliPayInForm(
            payIn: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card]),
            onCompleted: { _ in callbacks.outcomes += 1 },
            onFailed: { _ in callbacks.outcomes += 1 },
            onMethodChanged: { callbacks.methods.append($0) }
        )
    }

    private func fillCard(_ viewModel: PayabliPayInViewModel) {
        viewModel.cardholderName = "Jane Doe"
        viewModel.cardNumber = "4111111111111111"
        viewModel.cardExpiration = "02/30"
        viewModel.cardCvv = "123"
        viewModel.cardZip = "33139"
    }

    private func events(named name: String) async throws -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await telemetry?.flush()
        return await recorder.events.filter { $0.event == name }
    }

    /// Runs the main loop, bounded, until the condition holds or the timeout does.
    private func renderUntil(
        in host: UIHostingController<some View>,
        timeout: TimeInterval = 2,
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
private struct Shown: View {
    let isShown: Bool
    let form: PayabliPayInForm

    var body: some View {
        if isShown {
            form
        }
    }
}

/// Notes the callbacks the forms under test made.
private final class LeaseCallbacks {
    var methods: [PayabliPayInMethodType] = []
    var outcomes = 0

    var isEmpty: Bool {
        methods.isEmpty && outcomes == 0
    }
}

/// Counts the second forms a lease found.
private final class FoundCount {
    var times = 0
}

/// Whether the second screen is pushed.
private final class Route: ObservableObject {
    @Published var isPushed = false
}

/// A form on a root screen and another pushed over it.
private struct Navigation: View {
    let root: PayabliPayInForm
    let pushed: PayabliPayInForm
    @ObservedObject var route = Route()

    var body: some View {
        NavigationStack {
            root.navigationDestination(isPresented: $route.isPushed) { pushed }
        }
    }
}

/// Records every event the client sends.
private actor LeaseEventRecorder: TelemetryTransport {
    private(set) var events: [TelemetryEvent] = []

    func send(_ batch: [TelemetryEvent]) async -> TelemetrySendOutcome {
        events += batch
        return .delivered
    }
}

/// An app that never leaves the foreground.
private struct NoBackgrounding: AppLifecycle {
    func backgroundings() -> AsyncStream<BackgroundWindow> {
        AsyncStream { _ in }
    }
}

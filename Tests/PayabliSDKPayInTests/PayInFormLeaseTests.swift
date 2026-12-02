@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import SwiftUI
import XCTest

/// A flow is drawn by one form at a time: a form that appears while another draws the flow is skipped at once, draws
/// nothing and stays skipped until it leaves the screen.
@MainActor
final class PayInFormLeaseTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let recorder = LeaseEventRecorder()
    private var telemetry: TelemetryClient?

    func testASecondFormOverADrawnFlowDrawsNothingCallsNothingAndReportsNothing() async throws {
        let transport = MockPaymentCaptureTransport(responseBody: "{}")
        let payIn = flow(transport)
        payIn.formLease.secondFormFound = {}
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let secondForm = form(second, callbacks)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: secondForm))
        renderUntil(in: secondHost) { second.isInert }

        fillCard(second)
        secondForm.submitForOutcome()
        renderUntil(in: secondHost, timeout: 0.5) { !callbacks.isEmpty }

        XCTAssertTrue(payIn.formLease.isHeld(by: first), "the first form keeps the flow")
        XCTAssertTrue(second.isInert)
        XCTAssertFalse(first.isInert)
        XCTAssertEqual(drawnHeight(in: secondHost), 0, "a skipped form draws nothing")
        XCTAssertGreaterThan(drawnHeight(in: firstHost), 0)
        XCTAssertTrue(callbacks.isEmpty, "a skipped form calls no callback")
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "a skipped form sends nothing")
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "only the form drawing the flow reports it")
    }

    func testASecondFormIsFoundTheMomentItAppears() {
        let lease = PayInFormLease()
        let found = FoundCount()
        lease.secondFormFound = { found.times += 1 }
        let holder = Holder()
        XCTAssertTrue(lease.take(for: holder))
        let second = Holder()
        let seat = PayInFormSeat(form: second, lease: lease)

        seat.appear()

        XCTAssertEqual(found.times, 1, "found when it appears, with no wait")
        XCTAssertTrue(seat.isSkipped)
        XCTAssertFalse(seat.holdsFlow)
        withExtendedLifetime(holder) {}
    }

    func testASkippedFormStaysSkippedAfterTheFirstLeavesUntilItAppearsAgain() async throws {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: payIn)
        let second = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }
        XCTAssertEqual(found.times, 1)

        firstHost.rootView = Shown(isShown: false, form: form(first, callbacks))
        renderUntil(in: secondHost, timeout: 0.5) { payIn.formLease.isHeld(by: second) }

        XCTAssertFalse(payIn.formLease.isHeld(by: first))
        XCTAssertFalse(payIn.formLease.isHeld(by: second), "the skipped form does not take the flow the first gave back")
        XCTAssertTrue(second.isInert)
        XCTAssertEqual(drawnHeight(in: secondHost), 0)
        let presented = try await events(named: "form.presented")
        XCTAssertEqual(presented.count, 1, "a skipped form reports nothing")

        secondHost.rootView = Shown(isShown: false, form: form(second, callbacks))
        renderUntil(in: secondHost) { !second.isInert }
        secondHost.rootView = Shown(isShown: true, form: form(second, callbacks))
        renderUntil(in: secondHost) { payIn.formLease.isHeld(by: second) }

        XCTAssertTrue(payIn.formLease.isHeld(by: second), "appearing again with the flow free draws it")
        XCTAssertFalse(second.isInert)
        XCTAssertEqual(found.times, 1)
    }

    func testASkippedFormAppearingAgainWithoutLeavingStaysSkipped() {
        let lease = PayInFormLease()
        let found = FoundCount()
        lease.secondFormFound = { found.times += 1 }
        let holder = Holder()
        XCTAssertTrue(lease.take(for: holder))
        let skipped = Holder()
        let seat = PayInFormSeat(form: skipped, lease: lease)
        seat.appear()
        XCTAssertTrue(seat.isSkipped)

        lease.release(from: holder)
        seat.appear()

        XCTAssertTrue(seat.isSkipped, "a second appear without leaving is not a new appearance")
        XCTAssertFalse(seat.holdsFlow)
        XCTAssertEqual(found.times, 1)
        withExtendedLifetime(holder) {}
    }

    func testAFormThatLeavesGivesTheFlowBack() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let only = cardForm(on: payIn)
        let host = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(only, LeaseCallbacks())))
        renderUntil(in: host) { payIn.formLease.isHeld(by: only) }

        host.rootView = Shown(isShown: false, form: form(only, LeaseCallbacks()))
        renderUntil(in: host) { !payIn.formLease.isHeld(by: only) }

        XCTAssertFalse(payIn.formLease.isHeld(by: only))
        XCTAssertTrue(payIn.formLease.take(for: Holder()), "the flow is free for the next form")
    }

    func testAFormHandedAFlowAnotherFormDrawsIsFoundAsASecondForm() {
        let drawn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let other = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        drawn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let first = cardForm(on: drawn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, callbacks)))
        renderUntil(in: firstHost) { drawn.formLease.isHeld(by: first) }
        let second = cardForm(on: other)
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { other.formLease.isHeld(by: second) }

        second.update(component: drawn, operation: second.operation, configuration: second.configuration, labels: second.labels)

        XCTAssertFalse(other.formLease.isHeld(by: second), "the form gave its old flow back")
        XCTAssertTrue(drawn.formLease.isHeld(by: first))
        XCTAssertTrue(second.isInert)
        XCTAssertEqual(found.times, 1)
    }

    func testAFormPushedOverAFormOfTheSameFlowIsASecondForm() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        let found = FoundCount()
        payIn.formLease.secondFormFound = { found.times += 1 }
        let callbacks = LeaseCallbacks()
        let root = cardForm(on: payIn)
        let pushed = cardForm(on: payIn)
        let navigation = Navigation(root: form(root, callbacks), pushed: form(pushed, callbacks))
        let host = PayInUIKitHostingSupport.host(navigation)
        renderUntil(in: host) { payIn.formLease.isHeld(by: root) }

        navigation.route.isPushed = true
        renderUntil(in: host, timeout: 3) { !payIn.formLease.isHeld(by: root) }

        XCTAssertEqual(found.times, 1, "the pushed form appeared while the root still drew the flow")
        XCTAssertTrue(pushed.isInert)
        XCTAssertFalse(payIn.formLease.isHeld(by: pushed), "it stays skipped once the root has left")
    }

    func testAHolderGoneWithoutLeavingFreesTheFlowForTheNextForm() throws {
        let lease = PayInFormLease()
        lease.secondFormFound = { XCTFail("a holder that is gone leaves no second form") }
        var holder: Holder? = Holder()
        XCTAssertTrue(try lease.take(for: XCTUnwrap(holder)))

        holder = nil
        let next = Holder()
        let seat = PayInFormSeat(form: next, lease: lease)
        seat.appear()

        XCTAssertTrue(seat.holdsFlow)
        XCTAssertFalse(seat.isSkipped)
    }

    func testASkippedFormTellsTheHostNoMethod() {
        let payIn = flow(MockPaymentCaptureTransport(responseBody: "{}"))
        payIn.formLease.secondFormFound = {}
        let first = cardForm(on: payIn)
        let firstHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(first, LeaseCallbacks())))
        renderUntil(in: firstHost) { payIn.formLease.isHeld(by: first) }
        let callbacks = LeaseCallbacks()
        let second = PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card, .bankAccount])
        )
        let secondHost = PayInUIKitHostingSupport.host(Shown(isShown: true, form: form(second, callbacks)))
        renderUntil(in: secondHost) { second.isInert }

        second.selectedMethod = .bankAccount
        firstHost.rootView = Shown(isShown: false, form: form(first, LeaseCallbacks()))
        renderUntil(in: secondHost, timeout: 0.5) { !callbacks.methods.isEmpty }

        XCTAssertEqual(callbacks.methods, [], "a skipped form tells the host nothing, also once the first has left")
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

    /// The height the hosted view takes, without the window's safe area.
    private func drawnHeight(in host: UIHostingController<some View>) -> CGFloat {
        let insets = host.view.safeAreaInsets
        return host.sizeThatFits(in: CGSize(width: 390, height: 2000)).height - insets.top - insets.bottom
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

/// A form, by identity only.
private final class Holder {}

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

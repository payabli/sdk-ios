import Combine
@testable import PayabliDemo
@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// Card-present against a live paypoint on real hardware, up to the tap except in the one test a person
/// taps. Each test sets up what it needs, since a run may select or reorder methods. These register a
/// device against the paypoint the run names, which is a write.
@MainActor
final class TapToPayOnDeviceTests: XCTestCase {
    // Set in setUp, read by every test: the XCTest shape for a fixture that cannot
    // exist at init. Was accepted through the lint baseline until this line moved.
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var named: LiveTarget!

    override func setUp() async throws {
        try await super.setUp()
        named = try LiveEnvironment.named()
        LiveEnvironment.announce(named)
        _ = try await LiveEnvironment.requireAToken()
    }

    /// On a session of its own for the named environment, which may not be the one the host app
    /// installed at launch.
    private func makeTTP() throws -> PayabliTTP {
        let session = PayabliSession(
            config: try LiveEnvironment.config(for: named),
            wiring: .production,
            sink: SdkStateSink(),
            predecessor: nil
        )
        return PayabliTTP(
            session: session,
            provider: FiservCardReader(),
            attestation: AppAttestService(
                transport: session.transport,
                attestor: RealAppAttestor(),
                storage: KeychainStorage(migrating: PayabliKeychainKey.all),
                deviceIdentity: session.deviceIdentity
            ),
            // The session was never installed, so it reads as live only because the test says so.
            isLive: { true }
        )
    }

    private func attestation() throws -> AppAttestService {
        let session = PayabliSession(
            config: try LiveEnvironment.config(for: named),
            wiring: .production,
            sink: SdkStateSink(),
            predecessor: nil
        )
        return AppAttestService(
            transport: session.transport,
            attestor: RealAppAttestor(),
            storage: KeychainStorage(migrating: PayabliKeychainKey.all),
            deviceIdentity: session.deviceIdentity
        )
    }

    /// Brings this device to `.ready` and answers the handle it holds, so a test
    /// that needs an enrolled device says so rather than reading what another one
    /// left behind.
    ///
    /// A paypoint that issues activation codes leaves a device it has not seen
    /// pending, and no code can be minted from in here, so a run against one needs
    /// `PAYABLI_ACTIVATION_CODE`. That is reported as a skip rather than a pass.
    ///
    /// The session it readied comes back with the handle, because preparing a reader
    /// on a device costs minutes: a caller that made its own would pay for a second
    /// one to do the same thing.
    @discardableResult
    private func enrolledDevice() async throws -> (session: PayabliTTP, handle: String) {
        let ttp = try makeTTP()
        do {
            try await ttp.initialize()
        } catch let error as TapToPayError where error.type == .devicePendingActivation {
            let code = ProcessInfo.processInfo.environment["PAYABLI_ACTIVATION_CODE"] ?? ""
            guard !code.isEmpty else {
                throw XCTSkip(
                    "this device is pending activation on \(named.entry); set PAYABLI_ACTIVATION_CODE to a code "
                        + "minted for activation id \(ttp.activationId ?? "<none>")"
                )
            }
            do {
                try await ttp.activateDevice(activationCode: code)
            } catch let error as TapToPayError {
                // A code is minted for one handle. A device that registered again
                // since holds a different one, and no code for it can be obtained
                // from in here, so this is the run's state rather than a defect.
                guard error.detail?.localizedCaseInsensitiveContains("no active challenge") == true else {
                    throw error
                }
                throw XCTSkip(
                    "PAYABLI_ACTIVATION_CODE was minted for another handle; "
                        + "mint one for the handle testReportTheHandleThisDeviceHolds prints"
                )
            }
            try await ttp.initialize()
        }
        XCTAssertEqual(ttp.sessionState, .ready, "the session never became ready")
        let handle = try XCTUnwrap(
            try attestation().cachedDeviceId(for: named.entry),
            "reaching ready stored no binding for \(named.entry)"
        )
        return (ttp, handle)
    }

    /// The reader reports its configuration progress, and it reaches a host.
    ///
    /// Only a real reader raises this. A simulator answers `isSupported` false and
    /// never arms, so nothing below the device tier can tell a working stream from
    /// one nobody subscribed to.
    ///
    /// A device that has already armed configures in seconds and can report
    /// nothing at all. That is the reader's state rather than a defect, and it is
    /// reported as a skip: a run that asserted nothing would otherwise pass
    /// having tested nothing.
    func testTheReaderReportsItsConfigurationProgress() async throws {
        let ttp = try makeTTP()

        // Watched before `initialize()`, because the percentage lands on the
        // state while the configuration is running and is gone once it ends.
        var reported: [Int] = []
        let watcher = ttp.$sessionState.sink { state in
            if let percent = state.readerConfigurationPercent {
                reported.append(percent)
            }
        }
        defer { watcher.cancel() }
        do {
            try await bounded { try await ttp.initialize() }
        } catch is ArmingTimedOut {
            XCTFail("the reader did not finish arming within the time allowed")
            return
        } catch let error as TapToPayError where error.type == .devicePendingActivation {
            throw XCTSkip("this device is pending activation on \(named.entry)")
        }

        XCTAssertEqual(ttp.sessionState, .ready, "the reader never became ready")
        for percent in reported {
            XCTAssertTrue((0 ... 100).contains(percent), "reported \(percent), which is not a percentage")
        }
        XCTAssertNil(
            ttp.sessionState.readerConfigurationPercent,
            "the configuration ended and its percentage outlived it"
        )
        guard !reported.isEmpty else {
            throw XCTSkip(
                "this reader reported no configuration progress, which a device that has already armed "
                    + "does. Run it on a device that has not armed against \(named.entry)."
            )
        }
    }

    /// How long a reader has to finish arming before the test says it never did.
    /// Apple documents a first configuration as taking up to several minutes.
    private static let armingWait: UInt64 = 300_000_000_000

    /// Runs `work` and gives up on it rather than waiting for it.
    ///
    /// Cancelling the task that awaits `initialize()` does not reach the task
    /// `initialize()` is itself awaiting, so a reader wedged in preparation
    /// keeps that await suspended however early the timer fires. The deadline
    /// therefore has to resume this caller on its own, which means racing two
    /// unstructured tasks and taking whichever finishes first.
    private func bounded<T: Sendable>(
        _ work: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let once = ResumeOnce()

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let workTask = Task { @MainActor in
                do {
                    let value = try await work()
                    if !once.done {
                        once.done = true
                        continuation.resume(returning: value)
                    }
                } catch {
                    if !once.done {
                        once.done = true
                        continuation.resume(throwing: error)
                    }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.armingWait)
                if !once.done {
                    once.done = true
                    continuation.resume(throwing: ArmingTimedOut())
                }
                workTask.cancel()
            }
        }
    }

    /// Reaching `.ready` stores a binding that names this paypoint.
    func testReachingReadyStoresABindingForThisPaypoint() async throws {
        let held = try await enrolledDevice().handle

        let stored = try XCTUnwrap(
            try KeychainStorage(migrating: PayabliKeychainKey.all).string(forKey: PayabliKeychainKey.deviceBindings),
            "reaching ready stored no bindings item"
        )
        XCTAssertTrue(stored.contains(named.entry), "the stored binding does not name this paypoint")
        XCTAssertFalse(held.isEmpty)
        LiveEnvironment.reportIdentifier("DEVICE_HANDLE", held, env: named.name)
    }

    /// A second session holds the handle the first one did, which is the claim: a
    /// device registers once for a paypoint rather than once per call.
    ///
    /// Both sessions in one test, so the reuse does not rest on the order two tests
    /// happen to run in.
    ///
    /// This does not drop the binding first, and so does not prove the first session
    /// was the cold one. It cannot: dropping it makes the next registration mint a
    /// handle, an activation code is minted for a handle, and a paypoint that gates
    /// new devices then needs a code that could only be obtained after the drop.
    /// The cold sequence is what enrolled this device, and re-running it needs a
    /// person with the handle in hand.
    func testTheSessionAfterAnEnrolmentHoldsTheSameHandle() async throws {
        let store = try attestation()
        let first = try await enrolledDevice().handle

        let second = try makeTTP()
        try await second.initialize()

        XCTAssertEqual(second.sessionState, .ready)
        XCTAssertEqual(
            try store.cachedDeviceId(for: named.entry),
            first,
            "a second session registered another device for this paypoint"
        )
    }

    /// The paypoint is part of the binding: this device is not enrolled for one it
    /// never registered against, and asking does not disturb the one it did.
    func testAnotherPaypointIsNotThisDevicesEnrolment() async throws {
        let held = try await enrolledDevice().handle
        let store = try attestation()

        let other = "\(named.entry)_notARealPaypoint"
        let enrolledElsewhere = try await store.isAttested(for: other)
        XCTAssertFalse(enrolledElsewhere)
        XCTAssertNil(try store.cachedDeviceId(for: other))
        XCTAssertEqual(try store.cachedDeviceId(for: named.entry), held)
    }

    /// Reports the handle this device holds, registering first if it holds none.
    ///
    /// An activation code is minted for a handle, and a paypoint whose card-present
    /// service is not configured declines the service's own device list, so this is
    /// the way to learn one. Registration stores the binding before pending
    /// activation is surfaced, so a device that cannot reach `.ready` still has a
    /// handle to report.
    func testReportTheHandleThisDeviceHolds() async throws {
        let store = try attestation()
        if try store.cachedDeviceId(for: named.entry) == nil {
            _ = try? await makeTTP().initialize()
        }
        let held = try XCTUnwrap(
            try store.cachedDeviceId(for: named.entry),
            "this device holds no binding for \(named.entry) and registering stored none"
        )
        LiveEnvironment.reportIdentifier("DEVICE_HANDLE", held, env: named.name)
    }

    /// The value registration identifies this install by is the digest, is the same
    /// on every call, and is not the stored UUID.
    func testTheRegistrationIdentifierIsTheDigest() throws {
        let storage = KeychainStorage(migrating: PayabliKeychainKey.all)
        let first = try InstallIdentifier.hardwareId(storage: storage)
        let second = try InstallIdentifier.hardwareId(storage: storage)

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 32, "expected 128 bits of lowercase hex")
        XCTAssertNil(first.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789abcdef").inverted))

        let stored = try XCTUnwrap(storage.string(forKey: PayabliKeychainKey.installId))
        XCTAssertNotEqual(first, stored)
        LiveEnvironment.reportIdentifier("HARDWARE_ID", first, env: named.name)
    }

    /// A device that reached `.ready` initializes again under the same binding,
    /// which is the path a host re-entry takes.
    func testInitializingAgainKeepsTheBinding() async throws {
        let (ttp, before) = try await enrolledDevice()

        try await ttp.initialize()

        XCTAssertEqual(ttp.sessionState, .ready)
        XCTAssertEqual(try attestation().cachedDeviceId(for: named.entry), before)
    }

    /// A charge reaches the tap with the customer the demo's setting names.
    ///
    /// `charge()` is three steps: `POST /MoneyIn/initiate`, the tap, then
    /// `PATCH /MoneyIn/update`. Only the tap needs a person, so stopping at
    /// `.ready` leaves the initiate untested, and the initiate is where the
    /// customer, the amount and the device handle are sent.
    func testAChargeReachesTheTapWithTheDemoCustomer() async throws {
        try await assertChargeReachesTheTap(
            customer: TapToPayDemoCustomer.customerData,
            label: "demoCustomer"
        )
    }

    /// A whole charge a person taps, recording every state the session publishes.
    /// Runs only with `TEST_RUNNER_PAYABLI_TAP_BY_HAND=1`: nothing unattended can present a card.
    func testAChargeTappedByHandWalksItsActivities() async throws {
        guard ProcessInfo.processInfo.environment["PAYABLI_TAP_BY_HAND"] == "1" else {
            throw XCTSkip("set TEST_RUNNER_PAYABLI_TAP_BY_HAND=1 and tap a card when the reader asks")
        }
        let (ttp, _) = try await enrolledDevice()
        var seen: [PayabliTTPSessionState] = []
        let watcher = ttp.$sessionState.removeDuplicates().sink { seen.append($0) }
        defer { watcher.cancel() }
        LiveEnvironment.report("PAYABLI_TAP_BY_HAND tap a card on the iPhone now")

        var outcome = "approved"
        do {
            _ = try await ttp.charge(
                paymentDetails: PayabliTTPPaymentDetails(amount: 1.00),
                customer: TapToPayDemoCustomer.customerData,
                orderDescription: "device tests"
            )
        } catch {
            outcome = (error as? TapToPayError)?.type.rawValue ?? "\(type(of: error))"
        }
        let names = seen.map { "\($0)" }
        LiveEnvironment.report("PAYABLI_TAP_BY_HAND env=\(named.name) outcome=\(outcome) states=\(names)")
        XCTAssertEqual(seen.dropFirst().first, .charging(activity: .opening), "\(names)")
        XCTAssertTrue(seen.contains(.charging(activity: .waitingForCard)), "\(names)")
        XCTAssertTrue(seen.contains(.charging(activity: .closing)), "\(names)")
        XCTAssertEqual(ttp.sessionState, .ready, "\(names)")
        XCTAssertTrue(ttp.isReady)
    }

    /// A charge ended at the tap keeps its key: the service refuses a declared retry of it as a repeat before the reader
    /// opens, and a retry describing another payment is refused on the device.
    func testARetryOfAChargeEndedAtTheTapIsRefusedAsNotFinished() async throws {
        let (ttp, _) = try await enrolledDevice()
        let first = try await runChargeToTheTap(customer: TapToPayDemoCustomer.customerData, label: "keyHeld", on: ttp)
        XCTAssertEqual(first.result, .completed, "the first charge never reached the tap: \(first.reported)")

        let repeated = await retryRefusedBeforeTheTap(on: ttp, amount: 1.00)
        let other = await retryRefusedBeforeTheTap(on: ttp, amount: 2.00)

        LiveEnvironment.report(
            "PAYABLI_RETRY env=\(named.name) repeated=\(repeated?.type.rawValue ?? "none") "
                + "other=\(other?.type.rawValue ?? "none")"
        )
        XCTAssertEqual(repeated?.type, .chargeNotFinished)
        XCTAssertEqual(repeated?.capture, .unknown)
        XCTAssertEqual(other?.type, .retryNotSamePayment)
        XCTAssertEqual(ttp.sessionState, .ready)
    }

    /// Runs a declared retry and answers what it was refused with. A retry that reaches the tap, which means the
    /// service did not recognise the key, has its read ended and fails the test, whenever in the charge it gets there.
    private func retryRefusedBeforeTheTap(on ttp: PayabliTTP, amount: Decimal) async -> TapToPayError? {
        let tapped = TapReached()
        let watcher = ttp.$sessionState.sink { state in
            guard state == .charging(activity: .waitingForCard) else { return }
            tapped.reached = true
            Task { await ttp.provider.cancelReading() }
        }
        defer { watcher.cancel() }
        let finished = expectation(description: "the retry for \(amount) finished")
        let retry = Task { @MainActor () -> TapToPayError? in
            defer { finished.fulfill() }
            do {
                _ = try await ttp.charge(
                    paymentDetails: PayabliTTPPaymentDetails(amount: amount),
                    customer: TapToPayDemoCustomer.customerData,
                    orderDescription: "device tests",
                    attempt: .retry
                )
                return nil
            } catch {
                return error as? TapToPayError
            }
        }
        if await XCTWaiter().fulfillment(of: [finished], timeout: 60) != .completed {
            retry.cancel()
            await ttp.provider.cancelReading()
            XCTFail("the retry for \(amount) did not finish")
        }
        XCTAssertFalse(tapped.reached, "the retry for \(amount) reached the tap")
        return await retry.value
    }

    /// The same, with no customer. A paypoint that matches on an identifier refuses
    /// this at the initiate, before any card is presented.
    func testAChargeWithNoCustomerIsRefusedBeforeTheTap() async throws {
        try await assertChargeIsRefusedBeforeTheTap(
            customer: PayabliTTPCustomerData(),
            label: "noCustomer"
        )
    }

    /// Drives `charge()` and returns once the charge is waiting for a card.
    private func assertChargeReachesTheTap(
        customer: PayabliTTPCustomerData,
        label: String
    ) async throws {
        let outcome = try await runChargeToTheTap(customer: customer, label: label)
        XCTAssertEqual(
            outcome.result,
            .completed,
            "the charge never reached the tap with \(label): \(outcome.reported)"
        )
    }

    /// The other direction: the initiate refuses this and no card is ever asked for.
    private func assertChargeIsRefusedBeforeTheTap(
        customer: PayabliTTPCustomerData,
        label: String
    ) async throws {
        let outcome = try await runChargeToTheTap(customer: customer, label: label)
        XCTAssertNotEqual(
            outcome.result,
            .completed,
            "a charge naming nobody reached the tap on a paypoint that matches on an identifier"
        )
        XCTAssertTrue(
            outcome.reported.lowercased().contains("customer"),
            "refused for something other than the customer: \(outcome.reported)"
        )
    }

    private func runChargeToTheTap(
        customer: PayabliTTPCustomerData,
        label: String,
        on terminal: PayabliTTP? = nil
    ) async throws -> (result: XCTWaiter.Result, reported: String) {
        let ttp = if let terminal {
            terminal
        } else {
            try await enrolledDevice().session
        }

        let reachedTheTap = expectation(description: "the charge reached the tap")
        reachedTheTap.assertForOverFulfill = false
        let seen = OutcomeBox()

        let watcher = ttp.$sessionState.sink { state in
            if state == .charging(activity: .waitingForCard) {
                seen.recordInitiated()
                reachedTheTap.fulfill()
            }
        }

        let charging = Task { @MainActor in
            do {
                _ = try await ttp.charge(
                    paymentDetails: PayabliTTPPaymentDetails(amount: 1.00),
                    customer: customer,
                    orderDescription: "device tests"
                )
            } catch {
                seen.recordTerminal(error.localizedDescription)
            }
        }

        let result = await XCTWaiter().fulfillment(of: [reachedTheTap], timeout: 30)

        // The tap is a person's to make, so the read is ended here. Cancelling the
        // task is not enough on its own: the reader keeps its sheet up waiting for a
        // card, and the next test cannot prepare a reader while it is there, so a
        // run wedges on whichever charge test happens to go first. `cancelReading`
        // is what closes it, and the facade offers no public way to reach it.
        await ttp.provider.cancelReading()
        charging.cancel()
        watcher.cancel()
        _ = await charging.value

        // Names what was asserted, not only what the charge last threw: this test
        // ends the read itself, so a run that reached the tap still throws.
        LiveEnvironment.report(
            "PAYABLI_CHARGE env=\(named.name) customer=\(label) "
                + "asserted=\(result == .completed ? "reachedTheTap" : "didNotReachTheTap") \(seen.value)"
        )
        return (result, seen.value)
    }

    // MARK: - Contactless payment terms

    /// The platform answers for this merchant, against a reader that exists.
    ///
    /// The simulator suite drives this through a mock provider, so nothing there reaches the platform
    /// at all. What this adds is that the question survives the whole chain: facade, adapter, vendored
    /// reader, Apple.
    func testTheTermsQuestionIsAnsweredByTheLiveReader() async throws {
        let ttp = try await enrolledDevice().session

        let accepted = try await ttp.areTermsAccepted()

        XCTAssertTrue(
            accepted,
            "this paypoint's Apple merchant identifier has not accepted; the walk below needs one that has"
        )
        LiveEnvironment.reportIdentifier("TERMS_ACCEPTED", String(accepted), env: named.name)
    }

    /// Presenting completes against a live session.
    ///
    /// **What this does not prove, and cannot here.** Acceptance is keyed to the Apple merchant
    /// identifier the paypoint carries, and every paypoint reachable from this bench has already
    /// accepted. Apple refuses a second acceptance with `accountAlreadyLinked`, which the vendored
    /// reader swallows, so on an accepted merchant this call returns without presenting anything.
    /// That is the documented contract rather than a defect: a platform needing no acceptance returns
    /// without doing anything.
    ///
    /// So this covers the path reaching the platform and coming back. The sheet appearing needs a
    /// paypoint whose Apple merchant identifier has never accepted, which is a provisioning ask and is
    /// filed as one.
    func testPresentingTermsCompletesAgainstALiveReader() async throws {
        let ttp = try await enrolledDevice().session

        try await ttp.presentTerms()

        XCTAssertEqual(ttp.sessionState, .ready, "presenting must not disturb a session that was ready")
    }

    /// Presenting before a reader exists says so rather than failing quietly.
    ///
    /// The one guard on this member, and the one a host meets first: the sheet needs the session token
    /// the reader holds, so there is nothing to present from until `initialize()` has built one. It is
    /// provable here because it needs no acceptance state at all.
    func testPresentingWithoutASessionSaysThereIsNoReader() async throws {
        let ttp = try makeTTP()

        do {
            try await ttp.presentTerms()
            XCTFail("presenting without a prepared reader has to say so")
        } catch let error as TapToPayError {
            XCTAssertEqual(error.type, .unknown)
            XCTAssertEqual(error.detail, "Reader not prepared")
        }
    }
}

/// What a charge run saw, written from one task and read from another: whether it
/// reached the tap, and what it last threw.
///
/// Two fields rather than one, because this test ends the read itself once the tap
/// is reached. The charge throws even on a run that got there, and that throw is not
/// the verdict.
private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var initiated = false
    private var terminal: String?

    /// `terminal` is whatever the charge threw, the cancellation this test performs
    /// itself included.
    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return "reachedTheTap=\(initiated ? "yes" : "no") terminal=\(terminal ?? "none")"
    }

    /// Called when the charge starts waiting for a card.
    func recordInitiated() {
        lock.lock()
        defer { lock.unlock() }
        initiated = true
    }

    func recordTerminal(_ outcome: String) {
        lock.lock()
        defer { lock.unlock() }
        terminal = outcome
    }
}

/// Tells a reader that never armed from one that failed while arming.
private struct ArmingTimedOut: Error {}

/// Guards a continuation so the deadline and the work cannot both resume it.
/// Only touched from the main actor, which is where both racers run.
@MainActor
private final class ResumeOnce {
    var done = false
}

/// Whether a charge reached the tap, set by a state observer and read once the charge ends.
@MainActor
private final class TapReached {
    var reached = false
}

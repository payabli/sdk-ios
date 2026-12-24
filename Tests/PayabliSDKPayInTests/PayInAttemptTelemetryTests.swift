@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A money-moving completion reports which send of its key it was, and a correlator its other attempts share, and
/// nothing that names the key or a transaction.
@MainActor
final class PayInAttemptTelemetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayInKeyStore.process.forgetHeld()
    }

    private let recorder = AttemptRecordingTelemetryTransport()
    private var telemetry: TelemetryClient?
    private let transport = ScriptedTransport()

    // MARK: - Each route

    func testACaptureReportsItsFirstAttemptAndItsKeysCorrelator() async throws {
        transport.script = [.approved]
        let flow = makeFlow()

        _ = try await flow.capture(PayInFixture.request(cardOnly: true))

        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), ["payin.capture.completed"])
        XCTAssertEqual(events.first?.properties["attempt"], "1")
        XCTAssertEqual(events.first?.paymentCorrelator, correlator(of: transport.sentKeys.first))
    }

    func testAnAuthorizationReportsItsFirstAttemptAndItsKeysCorrelator() async throws {
        transport.script = [.approved]
        let flow = makeFlow()

        _ = try await flow.authorize(PayInFixture.request(cardOnly: true))

        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), ["payin.authorize.completed"])
        XCTAssertEqual(events.first?.properties["attempt"], "1")
        XCTAssertEqual(events.first?.paymentCorrelator, correlator(of: transport.sentKeys.first))
    }

    func testACaptureOfAnAuthorizationReportsItsFirstAttemptAndItsKeysCorrelator() async throws {
        transport.script = [.approved]
        let flow = makeFlow()

        _ = try await flow.captureAuthorizedTransaction(
            PayabliPayInAuthorizedRequest(transId: "trans-1", paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1))
        )

        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), ["payin.capture.completed"])
        XCTAssertEqual(events.first?.properties["attempt"], "1")
        XCTAssertEqual(events.first?.paymentCorrelator, correlator(of: transport.sentKeys.first))
    }

    func testAVoidReportsItsFirstAttemptAndItsKeysCorrelator() async throws {
        transport.script = [.approved]
        let flow = makeFlow()

        _ = try await flow.voidTransaction("trans-1")

        let events = await payInEvents()
        XCTAssertEqual(events.map(\.event), ["payin.void.completed"])
        XCTAssertEqual(events.first?.properties["attempt"], "1")
        XCTAssertEqual(events.first?.paymentCorrelator, correlator(of: transport.sentKeys.first))
    }

    // MARK: - Counting

    func testEachRetryUnderAHeldKeyCountsOnAndKeepsOneCorrelator() async throws {
        transport.script = [.lost, .lost, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.retry)) }
        _ = try await flow.capture(Self.request(.retry))

        let events = await payInEvents()
        XCTAssertEqual(Set(transport.sentKeys).count, 1, "\(transport.sentKeys)")
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2", "3"])
        XCTAssertEqual(Set(events.map(\.paymentCorrelator)), [correlator(of: transport.sentKeys.first)])
    }

    func testARepeatVoidCountsOnAndKeepsOneCorrelator() async throws {
        transport.script = [.lost, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.voidTransaction("trans-1") }
        _ = try await flow.voidTransaction("trans-1")

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(Set(events.map(\.paymentCorrelator)), [correlator(of: transport.sentKeys.first)])
    }

    func testAnAnsweredPaymentStartsOverUnderANewKey() async throws {
        transport.script = [.lost, .approved, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.voidTransaction("trans-1") }
        _ = try await flow.voidTransaction("trans-1")
        _ = try await flow.voidTransaction("trans-1")

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2", "1"])
        XCTAssertNotEqual(events[1].paymentCorrelator, events[2].paymentCorrelator)
    }

    func testTwoPaymentsNeverShareACorrelator() async throws {
        transport.script = [.approved, .approved]
        let flow = makeFlow()

        _ = try await flow.capture(Self.request(.newPayment, reference: "p1"))
        _ = try await flow.capture(Self.request(.newPayment, reference: "p2"))

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "1"])
        XCTAssertEqual(events.map(\.paymentCorrelator), transport.sentKeys.map { correlator(of: $0) })
        XCTAssertNotEqual(events.first?.paymentCorrelator, events.last?.paymentCorrelator)
    }

    func testPastTheHeldKeyCapacityEveryAttemptIsAFirstUnderItsOwnCorrelator() async {
        let capacity = HeldIdempotencyKeys.capacity
        transport.script = Array(repeating: .lost, count: capacity + 2)
        let flow = makeFlow()
        for index in 0 ..< capacity {
            _ = await PayInFixture.failure { _ = try await flow.voidTransaction("t-\(index)") }
        }

        _ = await PayInFixture.failure { _ = try await flow.voidTransaction("t-past") }
        _ = await PayInFixture.failure { _ = try await flow.voidTransaction("t-past") }

        let past = await payInEvents().suffix(2)
        XCTAssertEqual(past.map { $0.properties["attempt"] }, ["1", "1"])
        XCTAssertEqual(past.map(\.paymentCorrelator), transport.sentKeys.suffix(2).map { correlator(of: $0) })
        XCTAssertNotEqual(past.first?.paymentCorrelator, past.last?.paymentCorrelator)
    }

    func testACallCancelledMidSendReportsItsAttemptAndTheNextCallCountsOn() async throws {
        let hanging = HangingFirstSend(then: transport)
        transport.script = [.approved]
        let flow = makeFlow(over: hanging)

        let cancelled = Task { try await flow.voidTransaction("trans-1") }
        await hanging.firstArrival()
        cancelled.cancel()
        _ = try? await cancelled.value
        _ = try await flow.voidTransaction("trans-1")

        let events = await payInEvents()
        XCTAssertEqual(events.map { $0.properties["outcome"] }, ["interrupted", "approved"])
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(Set(events.map(\.paymentCorrelator)), [correlator(of: hanging.firstKey)])
    }

    func testARetryRefusedAfterTakingItsKeyReportsTheAttemptItTook() async {
        let refusal = PayabliPayInError.InvalidInput(field: "paymentMethod.cvv", reason: "Security code is invalid.")
        transport.script = [.lost, .refusedBeforeHandOff(refusal)]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.retry)) }

        let events = await payInEvents()
        XCTAssertEqual(events.last?.properties["outcome"], "refused_locally")
        XCTAssertEqual(events.map { $0.properties["attempt"] }, ["1", "2"])
        XCTAssertEqual(Set(events.map(\.paymentCorrelator)), [correlator(of: transport.sentKeys.first)])
    }

    // MARK: - The held key's count

    func testEachSendOfARecordedKeyIsOneMoreAttempt() throws {
        var keys = HeldIdempotencyKeys()
        let start = ContinuousClock.now
        var attempts: [Int] = []
        for _ in 0 ..< 3 {
            let held = try keys.reserve(scope: .void(transId: "t-1"), claimsHeld: true, now: start, mint: { "k1" })
            attempts.append(held.attempt)
            keys.settle(held, outcome: .unknown)
        }

        XCTAssertEqual(attempts, [1, 2, 3])
    }

    func testAKeyPastTheCapacityIsAFirstAttemptEveryTime() throws {
        var keys = HeldIdempotencyKeys()
        let start = ContinuousClock.now
        for index in 0 ..< HeldIdempotencyKeys.capacity {
            let held = try keys.reserve(
                scope: .void(transId: "t-\(index)"), claimsHeld: true, now: start, mint: { "k\(index)" }
            )
            keys.settle(held, outcome: .unknown)
        }

        let first = try keys.reserve(scope: .void(transId: "t-new"), claimsHeld: true, now: start, mint: { "k-a" })
        keys.settle(first, outcome: .unknown)
        let second = try keys.reserve(scope: .void(transId: "t-new"), claimsHeld: true, now: start, mint: { "k-b" })

        XCTAssertEqual([first.attempt, second.attempt], [1, 1])
        XCTAssertNotEqual(first.key, second.key)
    }

    // MARK: - No key, no attempt

    func testAnOperationThatTakesNoKeyCarriesNeitherAnAttemptNorACorrelator() async throws {
        let flow = makeFlow(over: RecordingIdempotencyTransport(bodies: [Self.stored, Self.transactionRecord]))
        let unreferenced = PayabliPayInRequest(
            paymentMethod: PayInFixture.request(cardOnly: true).paymentMethod,
            options: PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                paymentReference: "   "
            )
        )

        _ = try await flow.storeMethod(PayabliPayInStoreRequest(instrument: .card(Self.card), options: .init()))
        _ = try await flow.readTransaction("101-abc")
        _ = await PayInFixture.failure { _ = try await flow.capture(unreferenced) }
        flow.reportFormRefusal(
            PayabliPayInError.InvalidInput(field: "paymentMethod.cardnumber", reason: "Card number is invalid."),
            method: .card,
            operation: .capture
        )

        let events = await payInEvents()
        XCTAssertEqual(
            events.map(\.event),
            ["payin.storeMethod.completed", "payin.read.completed", "payin.capture.completed", "payin.capture.completed"]
        )
        for event in events {
            XCTAssertNil(event.properties["attempt"], event.event)
            XCTAssertNil(event.paymentCorrelator, event.event)
        }
    }

    // MARK: - Privacy

    func testNoEventOnTheWireCarriesTheKeyOrATransactionIdentifier() async throws {
        transport.script = [.lost, .approved, .approved, .approved, .approved]
        let flow = makeFlow()

        _ = await PayInFixture.failure { _ = try await flow.capture(Self.request(.newPayment)) }
        _ = try await flow.capture(Self.request(.retry))
        _ = try await flow.authorize(Self.request(.newPayment, reference: "p2"))
        _ = try await flow.captureAuthorizedTransaction(
            PayabliPayInAuthorizedRequest(transId: "trans-1", paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1))
        )
        _ = try await flow.voidTransaction("trans-1")

        let events = await payInEvents()
        XCTAssertEqual(events.count, 5)
        XCTAssertTrue(events.allSatisfy { $0.paymentCorrelator != nil })
        let facts = TelemetryDeviceFacts(
            deviceType: nil, deviceOs: "Ios", osVersion: nil, modelName: nil, packageName: nil
        )
        let wire = try JSONEncoder().encode(TelemetryBatchBody(
            entry: "entry",
            events: events.map { TelemetryEventBody($0, facts: facts) }
        ))
        for forbidden in Array(Set(transport.sentKeys)) + ["trans-1"] {
            XCTAssertNil(wire.range(of: Data(forbidden.utf8)), forbidden)
        }
    }

    // MARK: - Helpers

    private func makeFlow(over base: (any PayabliTransport)? = nil) -> PayabliPayIn {
        let telemetry = TelemetryClient(
            configuration: .init(entry: "entry", environment: "sandbox"),
            transport: recorder,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            lifecycle: NeverBackgrounded(),
            deviceId: { nil },
            queued: []
        )
        self.telemetry = telemetry
        TelemetryRecorders.install(telemetry)
        addTeardownBlock { TelemetryRecorders.clear() }
        let flow = PayabliPayIn(entryPoint: "entry", environment: .sandbox, transport: base ?? transport)
        let minted = Counter()
        flow.newIdempotencyKey = { "3f2a1c4e-0b6d-4e8f-9a1b-\(minted.next())" }
        return flow
    }

    /// The card-not-present flow's own events, in the order they were recorded.
    private func payInEvents() async -> [TelemetryEvent] {
        await TelemetryRecorders.settled()
        await telemetry?.flush()
        return await recorder.events.filter { $0.event.hasPrefix("payin.") }
    }

    private func correlator(of key: String?) -> String? {
        key.map { TelemetryPaymentCorrelator(idempotencyKey: $0).value }
    }

    /// A stored-card capture under `reference`, so a lost first attempt holds a key a retry takes.
    private static func request(_ attempt: PayabliAttempt, reference: String = "p1") -> PayabliPayInRequest {
        PayabliPayInRequest(
            paymentMethod: .stored(PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: "stored-1")),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                paymentReference: reference,
                attempt: attempt
            )
        )
    }

    private static let card = PayabliPayInCardData(
        cardNumber: "4111111111111111",
        expiryMonth: 12,
        expiryYear: 2030,
        securityCode: "123",
        holderName: "Jane",
        postalCode: "12345"
    )

    private static let stored = Data("""
    {"responseText":"Success","isSuccess":true,"responseData":{"referenceId":"stored-123","resultCode":1,\
    "resultText":"Approved","methodReferenceId":"stored-123"}}
    """.utf8)

    private static let transactionRecord = Data("""
    {"PaymentTransId": "101-abc", "TransStatus": 5, "Method": "card", "TotalAmount": 1.10}
    """.utf8)
}

/// Records every event the client sends.
private actor AttemptRecordingTelemetryTransport: TelemetryTransport {
    private(set) var events: [TelemetryEvent] = []

    func send(_ batch: [TelemetryEvent]) async -> TelemetrySendOutcome {
        events += batch
        return .delivered
    }
}

/// Holds the first request on the wire until its caller is cancelled, as a request in flight is; hands every later one
/// to `next`.
private final class HangingFirstSend: PayabliTransport, @unchecked Sendable {
    private let next: any PayabliTransport
    private let lock = NSLock()
    private var key: String?
    private var arrived = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    init(then next: any PayabliTransport) {
        self.next = next
    }

    var firstKey: String? {
        lock.withLock { key }
    }

    /// Returns once the first request has reached the transport.
    func firstArrival() async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock {
                if !arrived {
                    arrivalWaiters.append(continuation)
                }
                return arrived
            }
            if done {
                continuation.resume()
            }
        }
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        let (isFirst, waiters) = lock.withLock {
            let isFirst = !arrived
            let waiters = arrivalWaiters
            if isFirst {
                key = request.headers["idempotencyKey"]
            }
            arrived = true
            arrivalWaiters = []
            return (isFirst, waiters)
        }
        guard isFirst else { return try await next.perform(request) }
        PayabliSendMark.current?.set()
        waiters.forEach { $0.resume() }
        try await Task.sleep(for: .seconds(3600))
        throw URLError(.timedOut)
    }

    func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        let response = try await perform(request)
        try mapPayabliHTTPError(response: response)
        return try decodePayabliV2Envelope(T.self, from: response)
    }
}

/// An app that never leaves the foreground.
private struct NeverBackgrounded: AppLifecycle {
    func backgroundings() -> AsyncStream<BackgroundWindow> {
        AsyncStream { _ in }
    }
}

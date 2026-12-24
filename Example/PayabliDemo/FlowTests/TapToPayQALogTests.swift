import Combine
import PayabliSDKTapToPay
import XCTest

/// The Tap to Pay screen's log: the SDK's case names, newest first, at most a hundred lines.
final class TapToPayQALogTests: XCTestCase {
    func testEveryStateIsNamedByItsCase() {
        let names: [(PayabliTTPSessionState, String)] = [
            (.idle, "idle"),
            (.attestingDevice, "attestingDevice"),
            (.fetchingConfig, "fetchingConfig"),
            (.initializingReader(percent: nil), "initializingReader"),
            (.initializingReader(percent: 40), "initializingReader"),
            (.ready, "ready"),
            (.sessionExpired, "sessionExpired"),
            (.reinitializing, "reinitializing"),
            (.pendingActivation(activationId: "act-123"), "pendingActivation"),
            (.failed(reason: .serviceUnavailable), "failed"),
            (.pendingTerms, "pendingTerms"),
            (.charging(activity: .waitingForCard), "charging")
        ]
        for (state, name) in names {
            XCTAssertEqual(TapToPaySessionStatus.caseName(of: state), name, "\(name)")
        }
    }

    func testAPendingActivationNameCarriesNoId() {
        let name = TapToPaySessionStatus.caseName(of: .pendingActivation(activationId: "act-123"))

        XCTAssertFalse(name.contains("act-123"))
    }

    func testAStateChangeAddsOneLineNamedByItsCase() {
        var log = TapToPayQALog()

        log.record(.attestingDevice)
        log.record(.initializingReader(percent: 10))
        log.record(.initializingReader(percent: 40))

        XCTAssertEqual(log.entries.map(\.label), ["initializingReader", "attestingDevice"])
    }

    /// A change of payload alone is not a change of state for the Log.
    func testAChangeOfPayloadAloneAddsNoLine() {
        var log = TapToPayQALog()

        log.record(.charging(activity: .opening))
        log.record(.charging(activity: .waitingForCard))
        log.record(.failed(reason: .serviceUnavailable))
        log.record(.failed(reason: .deviceIneligible))

        XCTAssertEqual(log.entries.map(\.label), ["failed", "charging"])
    }

    @MainActor
    func testTheStateTheSessionIsAlreadyInAddsNoLine() {
        let states = CurrentValueSubject<PayabliTTPSessionState, Never>(.ready)

        let recorder = TapToPayQALogRecorder(states: states)

        XCTAssertTrue(recorder.entries.isEmpty)
    }

    /// The repair publishes `reinitializing` and `fetchingConfig` without a render between them.
    @MainActor
    func testEachStatePublishedBackToBackAddsALine() {
        let states = CurrentValueSubject<PayabliTTPSessionState, Never>(.sessionExpired)
        let recorder = TapToPayQALogRecorder(states: states)

        states.send(.reinitializing)
        states.send(.fetchingConfig)

        XCTAssertEqual(recorder.entries.map(\.label), ["fetchingConfig", "reinitializing"])
    }

    @MainActor
    func testProgressOfTheStateTheSessionIsAlreadyInAddsNoLine() {
        let states = CurrentValueSubject<PayabliTTPSessionState, Never>(.initializingReader(percent: 10))
        let recorder = TapToPayQALogRecorder(states: states)

        states.send(.initializingReader(percent: 40))

        XCTAssertTrue(recorder.entries.isEmpty)
    }

    @MainActor
    func testAStepsLineAndAStateShareTheLog() {
        let states = CurrentValueSubject<PayabliTTPSessionState, Never>(.idle)
        let recorder = TapToPayQALogRecorder(states: states)

        states.send(.attestingDevice)
        recorder.add("enable failed · code=3002")

        XCTAssertEqual(recorder.entries.map(\.label), ["enable failed · code=3002", "attestingDevice"])
    }

    @MainActor
    func testClearingTheScreensLogEmptiesIt() {
        let states = CurrentValueSubject<PayabliTTPSessionState, Never>(.idle)
        let recorder = TapToPayQALogRecorder(states: states)
        states.send(.attestingDevice)

        recorder.clear()

        XCTAssertTrue(recorder.entries.isEmpty)
    }

    /// The Log names the SDK's cases, and the status chip keeps its own short words.
    func testTheChipKeepsItsShortWords() {
        let words: [(PayabliTTPSessionState, String)] = [
            (.attestingDevice, "attesting"),
            (.fetchingConfig, "config"),
            (.initializingReader(percent: 40), "reader"),
            (.reinitializing, "reinit"),
            (.pendingActivation(activationId: "act-123"), "pending")
        ]
        for (state, word) in words {
            XCTAssertEqual(TapToPaySessionStatus(state).label, word, word)
        }
    }

    func testAProgressUpdateAfterClearAddsNoLine() {
        var log = TapToPayQALog()
        log.record(.initializingReader(percent: 10))

        log.clear()
        log.record(.initializingReader(percent: 40))

        XCTAssertTrue(log.entries.isEmpty)
    }

    func testTheNewestLineComesFirst() {
        var log = TapToPayQALog()

        log.add("attestingDevice")
        log.add("fetchingConfig")

        XCTAssertEqual(log.entries.map(\.label), ["fetchingConfig", "attestingDevice"])
    }

    func testTheLineAfterTheLimitDropsTheOldest() {
        var log = TapToPayQALog()

        for index in 0 ... TapToPayQALog.limit {
            log.add("line \(index)")
        }

        XCTAssertEqual(TapToPayQALog.limit, 100)
        XCTAssertEqual(log.entries.count, 100)
        XCTAssertEqual(log.entries.first?.label, "line 100")
        XCTAssertEqual(log.entries.last?.label, "line 1")
    }

    func testClearEmptiesTheLog() {
        var log = TapToPayQALog()
        log.add("ready")

        log.clear()

        XCTAssertTrue(log.entries.isEmpty)
    }
}

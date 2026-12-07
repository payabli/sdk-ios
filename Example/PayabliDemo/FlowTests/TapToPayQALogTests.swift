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

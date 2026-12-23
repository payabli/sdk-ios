import OSLog
@testable import PayabliSDKCore
import PayabliSDKTestUtils
import XCTest

/// The unified-log sink writes each level at its documented type, and never asks the system about `none`.
final class UnifiedLogSinkLevelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayabliSession.resetForTesting()
    }

    override func tearDown() {
        PayabliSession.resetForTesting()
        super.tearDown()
    }

    /// Reads the records back from the system's log. `.debug` and `.info` are left out, because whether the system
    /// stores them depends on its configuration.
    func testTheUnifiedLogHoldsWhatTheHostsLevelLetsThrough() throws {
        let marker = Int.random(in: 1_000_000 ... 9_999_999)
        let logger = PayabliLogger(category: .core)

        logger.fault("probe \(marker) before a level is set")
        PayabliSession.setLogLevel(.warn)
        logger.warning("probe \(marker) warn")
        logger.error("probe \(marker) error")
        logger.fault("probe \(marker) fault")
        PayabliSession.setLogLevel(LogLevel.none)
        logger.fault("probe \(marker) after none")

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let written = try store.getEntries(at: store.position(date: Date(timeIntervalSinceNow: -60)))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.payabli.sdk" && $0.composedMessage.hasPrefix("probe \(marker) ") }
        XCTAssertEqual(written.map(\.composedMessage), ["warn", "error", "fault"].map { "probe \(marker) \($0)" })
        XCTAssertEqual(written.map(\.level), [.error, .error, .fault])
        XCTAssertEqual(Set(written.map(\.category)), ["core"])
    }

    func testEachLevelHasItsUnifiedLogType() {
        XCTAssertEqual(UnifiedLogSink.logType(.debug), .debug)
        XCTAssertEqual(UnifiedLogSink.logType(.info), .info)
        XCTAssertEqual(UnifiedLogSink.logType(.warn), .error)
        XCTAssertEqual(UnifiedLogSink.logType(.error), .error)
        XCTAssertEqual(UnifiedLogSink.logType(.fault), .fault)
        XCTAssertNil(UnifiedLogSink.logType(LogLevel.none))
    }

    func testTheSinkKeepsNoRecordAtNone() {
        for category in PayabliLogger.Category.allCases {
            XCTAssertFalse(UnifiedLogSink().isLoggable(level: LogLevel.none, category: category), "\(category)")
        }
    }

    func testTheSinkKeepsAFaultInEveryCategory() {
        for category in PayabliLogger.Category.allCases {
            XCTAssertTrue(UnifiedLogSink().isLoggable(level: .fault, category: category), "\(category)")
        }
    }
}

@testable import PayabliSDKCore
import XCTest

/// A record reaches the sink only at or above the cutoff, only when the sink keeps it, and its message is
/// built only then.
final class LoggerGateTests: XCTestCase {
    private let ladder: [LogLevel] = [.debug, .info, .warn, .error, .fault, LogLevel.none]

    func testEveryLevelAgainstEveryCutoff() {
        for cutoff in ladder {
            let logger = PayabliLogger(category: .core, cutoff: { cutoff }, sink: AnsweringLogSink(keeps: true))
            for level in ladder {
                let expected = level != LogLevel.none && cutoff != LogLevel.none && level >= cutoff
                XCTAssertEqual(logger.isLoggable(level), expected, "level \(level) at cutoff \(cutoff)")
            }
        }
    }

    func testEachMethodWritesAtItsLevelOnlyFromItsCutoffUp() {
        let methods: [(LogLevel, (PayabliLogger) -> Void)] = [
            (.debug, { $0.debug("line") }),
            (.info, { $0.info("line") }),
            (.warn, { $0.warning("line") }),
            (.error, { $0.error("line") }),
            (.fault, { $0.fault("line") })
        ]
        for cutoff in ladder {
            for (level, log) in methods {
                let sink = RecordingLogSink()
                log(PayabliLogger(category: .core, cutoff: { cutoff }, sink: sink))

                let expected: [LogLevel] = cutoff != LogLevel.none && level >= cutoff ? [level] : []
                XCTAssertEqual(sink.records.map(\.level), expected, "\(level) at cutoff \(cutoff)")
            }
        }
    }

    func testAMessageBelowTheCutoffIsNeverBuilt() {
        let built = BuildCounter()
        let logger = PayabliLogger(category: .core, cutoff: { .error }, sink: RecordingLogSink())

        logger.debug(built.message())
        logger.info(built.message())
        logger.warning(built.message())

        XCTAssertEqual(built.count, 0)
    }

    func testAMessageTheSinkRefusesIsNeverBuiltOrWritten() {
        let built = BuildCounter()
        let sink = AnsweringLogSink(keeps: false)
        let logger = PayabliLogger(category: .core, cutoff: { .debug }, sink: sink)

        logger.fault(built.message())

        XCTAssertEqual(built.count, 0)
        XCTAssertEqual(sink.written, 0)
    }

    func testAMessageThatPassesIsBuiltOnce() {
        let built = BuildCounter()
        let logger = PayabliLogger(category: .core, cutoff: { .debug }, sink: RecordingLogSink())

        logger.error(built.message())

        XCTAssertEqual(built.count, 1)
    }

    func testTheSinkIsAskedWithTheRecordsLevelAndCategory() {
        let sink = AnsweringLogSink(keeps: true)
        let logger = PayabliLogger(category: .telemetry, cutoff: { .debug }, sink: sink)

        logger.warning("line")

        XCTAssertEqual(sink.asked.map(\.level), [.warn])
        XCTAssertEqual(sink.asked.map(\.category), [.telemetry])
    }
}

/// Answers `isLoggable` as told and counts what it is asked and given.
private final class AnsweringLogSink: LogSink, @unchecked Sendable {
    struct Question {
        let level: LogLevel
        let category: PayabliLogger.Category
    }

    private let keeps: Bool
    private let lock = NSLock()
    private var questions: [Question] = []
    private var writes = 0

    init(keeps: Bool) {
        self.keeps = keeps
    }

    var asked: [Question] {
        lock.withLock { questions }
    }

    var written: Int {
        lock.withLock { writes }
    }

    func isLoggable(level: LogLevel, category: PayabliLogger.Category) -> Bool {
        lock.withLock { questions.append(Question(level: level, category: category)) }
        return keeps
    }

    func write(level _: LogLevel, category _: PayabliLogger.Category, message _: PayabliLogMessage) {
        lock.withLock { writes += 1 }
    }
}

/// Counts how many messages were built.
private final class BuildCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var built = 0

    var count: Int {
        lock.withLock { built }
    }

    func message() -> PayabliLogMessage {
        lock.withLock { built += 1 }
        return "line"
    }
}

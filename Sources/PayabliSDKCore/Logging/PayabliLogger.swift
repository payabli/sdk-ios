import Foundation

/// Writes the SDK's diagnostics to its sink under `com.payabli.sdk`, taking only a `PayabliLogMessage`. In a record,
/// a digit run spans every character but an ASCII letter, and one with 12 digits in a row, or 12 in all without an
/// ASCII letter directly on both sides, is written `[REDACTED]`.
package struct PayabliLogger: Sendable {
    private let sink: any LogSink
    private let category: Category
    private let cutoff: @Sendable () -> LogLevel

    package enum Category: String, Sendable, CaseIterable {
        case core
        case auth
        case network
        case tokenization
        case taptopay
        case telemetry
    }

    /// The logger a shipping path uses, and the one place the unified log is named. Its cutoff is the host's
    /// level, read on every record, so a logger built before `setLogLevel` still follows it.
    ///
    /// - Parameter category: the diagnostics category every record is written under.
    package init(category: Category) {
        self.init(category: category, cutoff: { LogLevelSetting.shared.effective }, sink: UnifiedLogSink())
    }

    /// Internal, so it widens what a test can construct and not what production can.
    ///
    /// - Parameter category: the diagnostics category records are written under.
    /// - Parameter cutoff: the lowest level written, read on every record. It comes before `sink`, so a trailing
    ///   closure cannot supply it without its label.
    /// - Parameter sink: where the records go, a test's injection point in place of the unified log.
    init(category: Category, cutoff: @escaping @Sendable () -> LogLevel, sink: any LogSink) {
        self.category = category
        self.sink = sink
        self.cutoff = cutoff
    }

    package func debug(_ message: @autoclosure () -> PayabliLogMessage) {
        write(.debug, message)
    }

    package func info(_ message: @autoclosure () -> PayabliLogMessage) {
        write(.info, message)
    }

    package func warning(_ message: @autoclosure () -> PayabliLogMessage) {
        write(.warn, message)
    }

    package func error(_ message: @autoclosure () -> PayabliLogMessage) {
        write(.error, message)
    }

    package func fault(_ message: @autoclosure () -> PayabliLogMessage) {
        write(.fault, message)
    }

    /// Whether a record at `level` would be written: a record's level, at or above the cutoff, and one the sink
    /// keeps.
    ///
    /// - Parameter level: the record's level.
    /// - Returns: whether `write` would hand the record to the sink.
    func isLoggable(_ level: LogLevel) -> Bool {
        level.isRecordLevel && level >= cutoff() && sink.isLoggable(level: level, category: category)
    }

    /// Builds the message only when the record will be written, so a record below the cutoff costs no formatting.
    private func write(_ level: LogLevel, _ message: () -> PayabliLogMessage) {
        guard isLoggable(level) else { return }
        sink.write(level: level, category: category, message: message())
    }
}

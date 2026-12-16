import Foundation

/// Writes the SDK's diagnostics to its sink under `com.payabli.sdk`, taking only a `PayabliLogMessage`. In a record,
/// a digit run spans every character but an ASCII letter, and one with 12 digits in a row, or 12 in all without an
/// ASCII letter directly on both sides, is written `[REDACTED]`.
package struct PayabliLogger: Sendable {
    private let sink: any LogSink
    private let category: Category

    package static let subsystem = "com.payabli.sdk"

    package enum Category: String, Sendable, CaseIterable {
        case core
        case auth
        case network
        case tokenization
        case taptopay
        case telemetry
    }

    /// Severity of one record. Internal: what a host may set as a cutoff, and whether there is an off
    /// value, is not settled, and a public ladder would fix the spelling before that decision.
    enum Level: Sendable {
        case debug
        case info
        case warning
        case error
        case fault
    }

    /// The logger a shipping path uses. This is the one place the unified log is named, which is what
    /// makes every layer below take the logger it was given rather than build its own.
    ///
    /// - Parameter category: the diagnostics category every record is written under.
    package init(category: Category) {
        self.init(category: category, sink: UnifiedLogSink())
    }

    /// Internal, so it widens what a test can construct and not what production can.
    ///
    /// - Parameter category: the diagnostics category records are written under.
    /// - Parameter sink: where the records go, a test's injection point in place of the unified log.
    init(category: Category, sink: any LogSink) {
        self.category = category
        self.sink = sink
    }

    package func debug(_ message: PayabliLogMessage) {
        sink.write(level: .debug, category: category, message: message)
    }

    package func info(_ message: PayabliLogMessage) {
        sink.write(level: .info, category: category, message: message)
    }

    package func warning(_ message: PayabliLogMessage) {
        sink.write(level: .warning, category: category, message: message)
    }

    package func error(_ message: PayabliLogMessage) {
        sink.write(level: .error, category: category, message: message)
    }

    package func fault(_ message: PayabliLogMessage) {
        sink.write(level: .fault, category: category, message: message)
    }
}

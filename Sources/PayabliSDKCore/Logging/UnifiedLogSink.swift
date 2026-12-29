import os

/// The one writer to the unified log; `Scripts/check-log-symbols.py` holds the digest of this file's text.
/// A Debug build writes each record in the clear and a release build writes it `.private`.
struct UnifiedLogSink: LogSink {
    func isLoggable(level: LogLevel, category: PayabliLogger.Category) -> Bool {
        guard let type = Self.logType(level) else { return false }
        return OSLog(subsystem: "com.payabli.sdk", category: category.rawValue).isEnabled(type: type)
    }

    func write(level: LogLevel, category: PayabliLogger.Category, message: PayabliLogMessage) {
        guard let type = Self.logType(level) else { return }
        let logger = Logger(subsystem: "com.payabli.sdk", category: category.rawValue)
        #if DEBUG
            logger.log(level: type, "\(message.rendered, privacy: .public)")
        #else
            logger.log(level: type, "\(message.rendered, privacy: .private)")
        #endif
    }

    /// The unified log's type for a level. It has no warning type, so `warn` is written as an error, where
    /// `Logger.warning` writes too. `none` is no record's level and maps to nothing.
    static func logType(_ level: LogLevel) -> OSLogType? {
        switch level {
        case .debug: .debug
        case .info: .info
        case .warn, .error: .error
        case .fault: .fault
        case LogLevel.none: nil
        }
    }
}

import os

/// Writes to the unified log. The only file whose compiled code calls a unified-log function, and
/// `Scripts/check-log-symbols.py` holds the digest of its text, so a change to it is a change to that check too.
struct UnifiedLogSink: LogSink {
    func write(level: PayabliLogger.Level, category: PayabliLogger.Category, message: PayabliLogMessage) {
        let logger = Logger(subsystem: PayabliLogger.subsystem, category: category.rawValue)
        switch level {
        case .debug:
            logger.debug("\(message.rendered, privacy: .public)")
        case .info:
            logger.info("\(message.rendered, privacy: .public)")
        case .warning:
            logger.warning("\(message.rendered, privacy: .public)")
        case .error:
            logger.error("\(message.rendered, privacy: .public)")
        case .fault:
            logger.fault("\(message.rendered, privacy: .public)")
        }
    }
}

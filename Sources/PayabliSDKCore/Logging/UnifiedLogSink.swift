private import os

/// Writes to the unified log. The only file here that imports `os`, and privately, so no declaration in it can
/// hand an `os` type to the rest of the module.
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

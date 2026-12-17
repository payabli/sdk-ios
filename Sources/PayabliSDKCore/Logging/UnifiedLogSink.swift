import os

/// The one writer to the unified log; `Scripts/check-log-symbols.py` holds the digest of this file's text.
/// A Debug build writes each record in the clear and a release build writes it `.private`.
struct UnifiedLogSink: LogSink {
    func write(level: PayabliLogger.Level, category: PayabliLogger.Category, message: PayabliLogMessage) {
        let logger = Logger(subsystem: PayabliLogger.subsystem, category: category.rawValue)
        #if DEBUG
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
        #else
            switch level {
            case .debug:
                logger.debug("\(message.rendered, privacy: .private)")
            case .info:
                logger.info("\(message.rendered, privacy: .private)")
            case .warning:
                logger.warning("\(message.rendered, privacy: .private)")
            case .error:
                logger.error("\(message.rendered, privacy: .private)")
            case .fault:
                logger.fault("\(message.rendered, privacy: .private)")
            }
        #endif
    }
}

/// Where a finished log line is written, and the swap point for another backend. Anything that shortens a
/// value does so above here, so replacing the sink cannot skip it.
protocol LogSink: Sendable {
    /// Whether the backend keeps a record at `level`. The logger asks before it builds the message, and writes
    /// only when this and its own cutoff both allow it. No default: a sink states what it keeps.
    ///
    /// - Parameter level: the record's level, never ``LogLevel/none``.
    /// - Parameter category: the category the record would be written under.
    /// - Returns: whether a record at `level` would be kept.
    func isLoggable(level: LogLevel, category: PayabliLogger.Category) -> Bool

    /// Writes one record the logger has already let through.
    ///
    /// - Parameter level: the record's level.
    /// - Parameter category: the category it is written under.
    /// - Parameter message: the checked record.
    func write(level: LogLevel, category: PayabliLogger.Category, message: PayabliLogMessage)
}

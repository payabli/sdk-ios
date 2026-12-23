import Foundation

/// The severity ladder for the SDK's diagnostic records, in increasing severity, ending in ``none``. `a < b`
/// reads as "less severe than".
public enum LogLevel: Comparable, Sendable {
    // `Comparable` is synthesized from the declaration order, and only for an enum without a raw value: never give
    // it one, and never add a case after `none`.
    case debug
    case info
    case warn
    case error
    case fault

    /// Not a severity and never the level of a record: the cutoff that admits nothing.
    case none
}

public extension PayabliSession {
    /// Sets the cutoff for the SDK's diagnostic records.
    ///
    /// Callable before ``initialize(config:)``. Until it is called the SDK writes no records, and the level set
    /// stays in force across a new session.
    ///
    /// An SDK built for release, as its XCFrameworks are, writes each record's text as private, which the log shows
    /// as `<private>`.
    ///
    /// - Parameter level: the lowest severity to write; ``LogLevel/none`` writes nothing.
    static func setLogLevel(_ level: LogLevel) {
        LogLevelSetting.shared.setExplicit(level)
    }
}

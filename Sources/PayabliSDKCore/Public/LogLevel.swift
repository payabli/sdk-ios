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
    /// Names the cutoff for the SDK's diagnostic records. No record is held back by it yet.
    ///
    /// Callable before ``initialize(config:)``.
    ///
    /// - Parameter level: the lowest severity asked for.
    static func setLogLevel(_ level: LogLevel) {
        // Nothing reads the level yet, so it is dropped here.
        _ = level
    }
}

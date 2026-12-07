import Foundation

/// A value whose text is safe to write to the unified log: a name from a closed set, or a summary
/// built only from such names and numbers.
///
/// Adopting it is the decision that every value of the type may be logged, so a conformance names a
/// vocabulary the SDK owns, never a type that carries text from a host, a cardholder or the service.
package protocol PayabliLoggable {
    /// The text a log record shows for this value.
    var logDescription: String { get }
}

package extension PayabliLoggable where Self: RawRepresentable, RawValue == String {
    var logDescription: String {
        rawValue
    }
}

/// The text of one log record, built only from values known to be safe to write.
///
/// An interpolated value must be an `Int`, a `Double`, a `Bool`, a `PayabliLoggable`, or passed as `safe:`.
/// No overload takes an arbitrary `String`, so `"\(someString)"` does not compile.
package struct PayabliLogMessage: ExpressibleByStringInterpolation, PayabliLoggable, Sendable, Equatable {
    /// The finished text, as the sink writes it.
    package let rendered: String

    package var logDescription: String {
        rendered
    }

    package init(stringLiteral value: String) {
        rendered = value
    }

    package init(stringInterpolation: StringInterpolation) {
        rendered = stringInterpolation.rendered
    }

    /// Joins two messages, so a long record can be written across lines and still be built only from safe parts.
    ///
    /// - Parameter lhs: the start of the record.
    /// - Parameter rhs: the text that follows it.
    /// - Returns: the two texts, one after the other.
    package static func + (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> PayabliLogMessage {
        PayabliLogMessage(stringLiteral: lhs.rendered + rhs.rendered)
    }

    package struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var rendered = ""

        package init(literalCapacity: Int, interpolationCount _: Int) {
            rendered.reserveCapacity(literalCapacity)
        }

        package mutating func appendLiteral(_ literal: String) {
            rendered += literal
        }

        /// - Parameter value: a count, a status or a code.
        package mutating func appendInterpolation(_ value: Int) {
            rendered += String(value)
        }

        /// - Parameter value: a count, a status or a code, rendered `nil` when there is none.
        package mutating func appendInterpolation(_ value: Int?) {
            rendered += value.map(String.init) ?? "nil"
        }

        /// - Parameter value: a duration or an amount.
        package mutating func appendInterpolation(_ value: Double) {
            rendered += String(value)
        }

        /// - Parameter value: an amount as the SDK holds it.
        package mutating func appendInterpolation(_ value: Decimal) {
            rendered += "\(value)"
        }

        /// - Parameter value: a flag.
        package mutating func appendInterpolation(_ value: Bool) {
            rendered += String(value)
        }

        /// - Parameter value: a value whose type declares every instance loggable.
        package mutating func appendInterpolation(_ value: some PayabliLoggable) {
            rendered += value.logDescription
        }

        /// A string the call site vouches for: a constant the SDK declares, a route template, a platform error
        /// domain, or an identifier the logging rules name as loggable. Never text from a host, a cardholder or
        /// the service's own words.
        ///
        /// - Parameter value: the vetted string.
        package mutating func appendInterpolation(safe value: String) {
            rendered += value
        }
    }
}

// MARK: - The vocabularies Core logs

extension HTTPMethod: PayabliLoggable {}

extension SdkState: PayabliLoggable {
    package var logDescription: String {
        diagnosticName
    }
}

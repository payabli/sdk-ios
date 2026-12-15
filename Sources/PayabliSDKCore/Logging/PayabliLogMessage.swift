import Foundation

/// A value every instance of which may be written to the unified log: a name from a closed set the SDK owns,
/// or a summary built only from such names and numbers. Never a type that carries text from a host, a
/// cardholder or the service.
package protocol PayabliLoggable {
    /// The text a log record shows for this value.
    var logDescription: String { get }
}

/// A `CaseIterable` enum with `String` raw values logs each case by its raw value.
package extension PayabliLoggable where Self: RawRepresentable & CaseIterable, RawValue == String {
    var logDescription: String {
        rawValue
    }
}

/// The text of one log record, built only from values known to be safe to write.
///
/// An interpolated value is a number, a flag, a `PayabliLoggable`, or a string passed as `safe:` or `identifier:`.
/// A literal part is a `StaticString`, so a runtime `String` enters only through those two labels.
package struct PayabliLogMessage: ExpressibleByStringInterpolation, PayabliLoggable, Sendable, Equatable {
    /// The finished text, as the sink writes it.
    package let rendered: String

    package var logDescription: String {
        rendered
    }

    package init(stringLiteral value: StaticString) {
        rendered = value.description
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
        PayabliLogMessage(rendered: lhs.rendered + rhs.rendered)
    }

    private init(rendered: String) {
        self.rendered = rendered
    }

    /// A last check on a value the call site already knows to be an identifier: 1 to 64 ASCII letters, digits, `.`,
    /// `_` or `-`, with no run of 12 digits. A card number written with separators passes it, so what keeps card data
    /// out is the call site passing only a field the service defines as an identifier.
    ///
    /// - Parameter value: an identifier or code the SDK did not write itself, or nil.
    /// - Returns: the value, `"<nil>"` when there is none, or `"[unexpected]"` when its shape is not an identifier's.
    package static func loggableIdentifier(_ value: String?) -> String {
        guard let value else { return "<nil>" }
        var digitRun = 0
        for scalar in value.unicodeScalars {
            let isDigit = ("0" ... "9").contains(scalar)
            digitRun = isDigit ? digitRun + 1 : 0
            let isWordCharacter = ("a" ... "z").contains(scalar) || ("A" ... "Z").contains(scalar) || "._-".unicodeScalars.contains(scalar)
            guard isDigit || isWordCharacter, digitRun < 12 else { return "[unexpected]" }
        }
        return (1 ... 64).contains(value.count) ? value : "[unexpected]"
    }

    package struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var rendered = ""

        package init(literalCapacity: Int, interpolationCount _: Int) {
            rendered.reserveCapacity(literalCapacity)
        }

        package mutating func appendLiteral(_ literal: StaticString) {
            rendered += literal.description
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

        /// - Parameter value: a field the service or a platform defines as an identifier or a code, never one that can
        ///   hold text a person typed. It is written as `PayabliLogMessage.loggableIdentifier(_:)` returns it.
        package mutating func appendInterpolation(identifier value: String?) {
            rendered += PayabliLogMessage.loggableIdentifier(value)
        }
    }
}

// MARK: - The vocabularies Core logs

extension HTTPMethod: PayabliLoggable {}

extension SdkState: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .uninitialized: "uninitialized"
        case .ready: "ready"
        case .reinitializeRequired: "reinitialize_required"
        }
    }
}

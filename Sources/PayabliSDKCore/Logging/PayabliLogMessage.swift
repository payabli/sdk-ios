import Foundation

/// A value every instance of which may be written to the unified log: a name from a closed set the SDK owns,
/// or a summary built only from such names and numbers. Never a type that carries text from a host, a
/// cardholder or the service.
package protocol PayabliLoggable {
    /// The text a log record shows for this value.
    var logDescription: String { get }
}

/// The text of one log record, built only from values known to be safe to write.
///
/// An interpolated value is a number, a flag, a `PayabliLoggable`, a list of `PayabliLoggable`s, or a string passed as
/// `identifier:`. A literal part is a `StaticString`, so a runtime `String` enters only through that label.
///
/// Every message is checked once more as it is built: each run of 12 or more decimal digits, in any script, is written
/// `[REDACTED]`. A run continues across up to 3 characters that are neither a letter nor a digit (spaces, line breaks,
/// punctuation, invisible format characters) and ends at a letter or a longer gap. Two numbers written side by side,
/// or with a short separator between them, are one run.
package struct PayabliLogMessage: ExpressibleByStringInterpolation, PayabliLoggable, Sendable, Equatable {
    /// The finished text, as the sink writes it.
    package let rendered: String

    package var logDescription: String {
        rendered
    }

    package init(stringLiteral value: StaticString) {
        self.init(rendered: value.description)
    }

    package init(stringInterpolation: StringInterpolation) {
        self.init(rendered: stringInterpolation.rendered)
    }

    /// Builds every message, so no text reaches `rendered` without the digit check.
    ///
    /// - Parameter rendered: the assembled text, before the check.
    private init(rendered: String) {
        self.rendered = Self.longDigitRunsRedacted(rendered)
    }

    /// Joins two messages, so a long record can be written across lines and still be built only from safe parts.
    ///
    /// - Parameter lhs: the start of the record.
    /// - Parameter rhs: the text that follows it.
    /// - Returns: the two texts, one after the other, checked as one record.
    package static func + (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> PayabliLogMessage {
        PayabliLogMessage(rendered: lhs.rendered + rhs.rendered)
    }

    /// The most digits a run holds and is still written.
    private static let longestWrittenRun = 11

    /// The most characters that are neither a letter nor a digit a run continues across.
    private static let widestGapInARun = 3

    /// The tags a credential's value starts with, lowercased: the service's token types and a compact JWS.
    private static let credentialTags = ["pyb_", "rt_", "at_", "act_", "sk_", "pk_", "eyj"]

    /// Replaces each run of 12 or more decimal digits with `[REDACTED]`, the gaps inside the run included.
    ///
    /// - Parameter text: the text to check.
    /// - Returns: the text with every long run replaced; unchanged when it holds none.
    private static func longDigitRunsRedacted(_ text: String) -> String {
        let runs = longDigitRuns(in: text)
        guard !runs.isEmpty else { return text }
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var next = 0
        for run in runs {
            output.append(contentsOf: scalars[next ..< run.lowerBound])
            output.append(contentsOf: "[REDACTED]".unicodeScalars)
            next = run.upperBound + 1
        }
        output.append(contentsOf: scalars[next...])
        return String(output)
    }

    /// Finds each run of 12 or more decimal digits: digits of any script, continued across gaps of up to 3 characters
    /// that are neither a letter nor a digit, and ended by a letter or a longer gap.
    ///
    /// - Parameter text: the text to scan.
    /// - Returns: the scalar offsets of each long run, from its first digit to its last.
    private static func longDigitRuns(in text: String) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        var first: Int?
        var last = 0
        var digits = 0
        var gap = 0
        func close() {
            if let first, digits > longestWrittenRun {
                runs.append(first ... last)
            }
            first = nil
            digits = 0
            gap = 0
        }
        for (offset, scalar) in text.unicodeScalars.enumerated() {
            if scalar.properties.numericType == .decimal {
                if first == nil {
                    first = offset
                }
                last = offset
                digits += 1
                gap = 0
            } else if scalar.properties.isAlphabetic {
                close()
            } else if first != nil {
                gap += 1
                if gap > widestGapInARun {
                    close()
                }
            }
        }
        close()
        return runs
    }

    /// A last check on a value the call site already knows to be an identifier: 1 to 64 ASCII letters, digits, `.`,
    /// `_` or `-`, holding no run of 12 digits across those separators and not starting with a credential's tag
    /// (`pyb_`, `rt_`, `at_`, `act_`, `sk_`, `pk_`, or `eyJ`, in any case). It cannot tell an untagged secret of 64
    /// characters or fewer from an identifier, so the call site passes only a field the service defines as one.
    ///
    /// - Parameter value: an identifier or code the SDK did not write itself, or nil.
    /// - Returns: the value, `"<nil>"` when there is none, or `"[unexpected]"` when its shape is not an identifier's.
    package static func loggableIdentifier(_ value: String?) -> String {
        guard let value else { return "<nil>" }
        let isIdentifierShaped = value.unicodeScalars.allSatisfy { scalar in
            ("0" ... "9").contains(scalar) || ("a" ... "z").contains(scalar) || ("A" ... "Z").contains(scalar)
                || "._-".unicodeScalars.contains(scalar)
        }
        let lowercased = value.lowercased()
        guard isIdentifierShaped,
              (1 ... 64).contains(value.count),
              longDigitRuns(in: value).isEmpty,
              !credentialTags.contains(where: { lowercased.hasPrefix($0) })
        else { return "[unexpected]" }
        return value
    }

    /// A transaction id has a fixed form, and its hex part can hold a 12-digit run, so the form is checked instead.
    ///
    /// - Parameter value: a transaction id the service minted, or nil.
    /// - Returns: the value when it is `<paypoint number>-<32 lowercase hex>` or has the hex in a UUID's dashed groups,
    ///   `"<nil>"` when there is none, and `"[unexpected]"` otherwise.
    package static func loggableTransactionId(_ value: String?) -> String {
        guard let value else { return "<nil>" }
        let groups = value.split(separator: "-", omittingEmptySubsequences: false).map { Array($0.unicodeScalars) }
        let digits = Array("0123456789".unicodeScalars)
        let hex = Array("0123456789abcdef".unicodeScalars)
        let paypoint = groups[0]
        let rest = groups.dropFirst()
        let isTransactionId = (1 ... 10).contains(paypoint.count) && paypoint.allSatisfy { digits.contains($0) }
            && [[32], [8, 4, 4, 4, 12]].contains(rest.map(\.count))
            && rest.allSatisfy { group in group.allSatisfy { hex.contains($0) } }
        return isTransactionId ? value : "[unexpected]"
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

        /// - Parameter value: a duration, rendered at 3 decimal places with `.` as the separator in every locale.
        package mutating func appendInterpolation(_ value: Double) {
            rendered += String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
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

        /// - Parameter values: values whose type declares every instance loggable, written separated by `, `.
        package mutating func appendInterpolation(_ values: [some PayabliLoggable]) {
            rendered += values.map(\.logDescription).joined(separator: ", ")
        }

        /// - Parameter value: a field the service or a platform defines as an identifier or a code, never one that can
        ///   hold text a person typed. It is written as `PayabliLogMessage.loggableIdentifier(_:)` returns it.
        package mutating func appendInterpolation(identifier value: String?) {
            rendered += PayabliLogMessage.loggableIdentifier(value)
        }

        /// - Parameter value: a transaction id the service minted. It is written as
        ///   `PayabliLogMessage.loggableTransactionId(_:)` returns it.
        package mutating func appendInterpolation(transactionId value: String?) {
            rendered += PayabliLogMessage.loggableTransactionId(value)
        }
    }
}

/// A route as the service declares it, with each identifier it carries left as a `{placeholder}`. Only a string
/// literal makes one, so no resolved path can become a route.
package struct RouteTemplate: PayabliLoggable, Sendable, Equatable, ExpressibleByStringLiteral {
    private let literal: StaticString

    package init(stringLiteral value: StaticString) {
        literal = value
    }

    /// The template's text, for building the path a request is sent to.
    package var template: String {
        literal.description
    }

    package var logDescription: String {
        template
    }

    package static func == (lhs: RouteTemplate, rhs: RouteTemplate) -> Bool {
        lhs.template == rhs.template
    }
}

// MARK: - The vocabularies Core logs

extension HTTPMethod: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .get: "GET"
        case .post: "POST"
        case .patch: "PATCH"
        case .put: "PUT"
        case .delete: "DELETE"
        }
    }
}

extension PayabliLogger.Category: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .core: "core"
        case .auth: "auth"
        case .network: "network"
        case .tokenization: "tokenization"
        case .taptopay: "taptopay"
        case .telemetry: "telemetry"
        }
    }
}

extension SdkState: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .uninitialized: "uninitialized"
        case .ready: "ready"
        case .reinitializeRequired: "reinitialize_required"
        }
    }
}

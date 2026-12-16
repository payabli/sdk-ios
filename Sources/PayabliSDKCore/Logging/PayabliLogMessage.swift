import Foundation

/// A value every instance of which may be written to the unified log: a name from a closed set the SDK owns,
/// or a summary built only from such names and numbers. Never a type that carries text from a host, a
/// cardholder or the service.
package protocol PayabliLoggable {
    /// The text a log record shows for this value.
    var logDescription: String { get }
}

/// One log record: literal text, numbers, flags, `PayabliLoggable` values and `identifier:` strings, nothing else.
/// A digit run spans every character but an ASCII letter. A run is written `[REDACTED]` when it holds 12 digits in a
/// row, or 12 in all without an ASCII letter directly before its first digit and directly after its last.
package struct PayabliLogMessage: ExpressibleByStringInterpolation, Sendable, Equatable {
    /// The finished text, as the sink writes it.
    package let rendered: String

    /// The text before the digit check, so a joined or nested record is checked as one.
    private let unchecked: String

    package init(stringLiteral value: StaticString) {
        self.init(unchecked: value.description)
    }

    package init(stringInterpolation: StringInterpolation) {
        self.init(unchecked: stringInterpolation.unchecked)
    }

    /// Builds every message, so no text reaches `rendered` without the digit check.
    ///
    /// - Parameter unchecked: the assembled text, before the check.
    private init(unchecked: String) {
        self.unchecked = unchecked
        rendered = Self.longDigitRunsRedacted(unchecked)
    }

    /// Joins two messages, so a long record can be written across lines and still be built only from safe parts.
    ///
    /// - Parameter lhs: the start of the record.
    /// - Parameter rhs: the text that follows it.
    /// - Returns: the two texts, one after the other, checked as one record.
    package static func + (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> PayabliLogMessage {
        PayabliLogMessage(unchecked: lhs.unchecked + rhs.unchecked)
    }

    /// Compares two messages by the text the sink would write.
    ///
    /// - Parameter lhs: one message.
    /// - Parameter rhs: the other message.
    /// - Returns: whether both render the same text.
    package static func == (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> Bool {
        lhs.rendered == rhs.rendered
    }

    /// The fewest digits that make a run a card number's length.
    private static let cardNumberLength = 12

    /// The tags a credential's value starts with, lowercased: the service's token types and a compact JWS.
    private static let credentialTags = ["pyb_", "rt_", "at_", "act_", "sk_", "pk_", "eyj"]

    /// Replaces each run `longDigitRuns(in:)` finds with `[REDACTED]`, the characters between its digits included.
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

    /// Finds each digit run, in any script, that holds 12 digits in a row, or 12 in all without an ASCII letter
    /// directly before its first digit and directly after its last. A run spans every character but an ASCII letter.
    ///
    /// - Parameter text: the text to scan.
    /// - Returns: the scalar offsets of each such run, from its first digit to its last.
    private static func longDigitRuns(in text: String) -> [ClosedRange<Int>] {
        let scalars = Array(text.unicodeScalars)
        func isLetter(at offset: Int) -> Bool {
            scalars.indices.contains(offset) && isASCIILetter(scalars[offset])
        }
        var runs: [ClosedRange<Int>] = []
        var first: Int?
        var last = 0
        var digits = 0
        var block = 0
        var longestBlock = 0
        func close() {
            if let first {
                let isLetterBounded = isLetter(at: first - 1) && isLetter(at: last + 1)
                if longestBlock >= cardNumberLength || (digits >= cardNumberLength && !isLetterBounded) {
                    runs.append(first ... last)
                }
            }
            first = nil
            digits = 0
            block = 0
            longestBlock = 0
        }
        for (offset, scalar) in scalars.enumerated() {
            let numericType = scalar.properties.numericType
            if numericType == .decimal || numericType == .digit {
                if first == nil {
                    first = offset
                }
                last = offset
                digits += 1
                block += 1
                longestBlock = max(longestBlock, block)
            } else if isASCIILetter(scalar) {
                close()
            } else {
                block = 0
            }
        }
        close()
        return runs
    }

    /// Only an ASCII letter ends a digit run: a mark, a filler or a dash-like letter elsewhere in Unicode is a gap.
    ///
    /// - Parameter scalar: the character to classify.
    /// - Returns: whether it is `A` to `Z` or `a` to `z`.
    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("A" ... "Z").contains(scalar) || ("a" ... "z").contains(scalar)
    }

    /// Checks an identifier's shape: 1 to 64 ASCII letters, digits, `.`, `_` or `-`, no run the record check redacts, and
    /// no credential tag (`pyb_`, `rt_`, `at_`, `act_`, `sk_`, `pk_`, `eyJ`, any case) at the start or after a `.`, `_`
    /// or `-`. An untagged secret passes, so the call site passes only a field the service defines as an identifier.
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
              !credentialTags.contains(where: { tag in
                  lowercased.hasPrefix(tag) || [".", "_", "-"].contains { lowercased.contains($0 + tag) }
              })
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
        fileprivate var unchecked = ""

        package init(literalCapacity: Int, interpolationCount _: Int) {
            unchecked.reserveCapacity(literalCapacity)
        }

        package mutating func appendLiteral(_ literal: StaticString) {
            unchecked += literal.description
        }

        /// - Parameter value: a count, a status or a code.
        package mutating func appendInterpolation(_ value: Int) {
            unchecked += String(value)
        }

        /// - Parameter value: a count, a status or a code, rendered `nil` when there is none.
        package mutating func appendInterpolation(_ value: Int?) {
            unchecked += value.map(String.init) ?? "nil"
        }

        /// - Parameter value: a duration, rendered at 3 decimal places with `.` as the separator in every locale.
        package mutating func appendInterpolation(_ value: Double) {
            unchecked += String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        }

        /// - Parameter value: an amount as the SDK holds it.
        package mutating func appendInterpolation(_ value: Decimal) {
            unchecked += "\(value)"
        }

        /// - Parameter value: a flag.
        package mutating func appendInterpolation(_ value: Bool) {
            unchecked += String(value)
        }

        /// Takes another record's text before its digit check, so the joined text is checked as one.
        ///
        /// - Parameter message: a record built the same way.
        package mutating func appendInterpolation(_ message: PayabliLogMessage) {
            unchecked += message.unchecked
        }

        /// - Parameter value: a value whose type declares every instance loggable.
        package mutating func appendInterpolation(_ value: some PayabliLoggable) {
            unchecked += value.logDescription
        }

        /// Writes each value's log text, separated by `, `.
        ///
        /// - Parameter values: values whose type declares every instance loggable.
        package mutating func appendInterpolation(_ values: [some PayabliLoggable]) {
            unchecked += values.map(\.logDescription).joined(separator: ", ")
        }

        /// - Parameter value: a field the service or a platform defines as an identifier or a code, never one that can
        ///   hold text a person typed. It is written as `PayabliLogMessage.loggableIdentifier(_:)` returns it.
        package mutating func appendInterpolation(identifier value: String?) {
            unchecked += PayabliLogMessage.loggableIdentifier(value)
        }

        /// - Parameter value: a transaction id the service minted. It is written as
        ///   `PayabliLogMessage.loggableTransactionId(_:)` returns it.
        package mutating func appendInterpolation(transactionId value: String?) {
            unchecked += PayabliLogMessage.loggableTransactionId(value)
        }
    }
}

/// A route as the service declares it, with each identifier it carries left as a `{placeholder}`. Only a string
/// literal makes one, so no resolved path can become a route.
package struct RouteTemplate: PayabliLoggable, Sendable, Equatable, ExpressibleByStringLiteral {
    private let literal: StaticString

    /// Makes a route from the template written in the source.
    ///
    /// - Parameter value: the route's template, as `/api/v2/MoneyIn/void/{transId}`.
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

    /// Compares two routes by their template text.
    ///
    /// - Parameter lhs: one route.
    /// - Parameter rhs: the other route.
    /// - Returns: whether the two templates are the same text.
    package static func == (lhs: RouteTemplate, rhs: RouteTemplate) -> Bool {
        lhs.template == rhs.template
    }
}

// MARK: - The vocabularies Core logs

/// The `NSError` domain of an error, named only when it is one the SDK or the platform defines.
package enum ErrorDomain: Sendable, CaseIterable, PayabliLoggable {
    case url, cocoa, posix, osStatus, cfNetwork, deviceCheck, tapToPay, payIn, session, other

    /// Names the domain of an error by comparing it with each known domain's text.
    ///
    /// - Parameter error: the error whose domain is named.
    package init(of error: any Error) {
        let domain = (error as NSError).domain
        self = Self.allCases.first { $0 != .other && $0.logDescription == domain } ?? .other
    }

    package var logDescription: String {
        switch self {
        case .url: "NSURLErrorDomain"
        case .cocoa: "NSCocoaErrorDomain"
        case .posix: "NSPOSIXErrorDomain"
        case .osStatus: "NSOSStatusErrorDomain"
        case .cfNetwork: "kCFErrorDomainCFNetwork"
        case .deviceCheck: "com.apple.devicecheck.error"
        case .tapToPay: "com.payabli.ttp"
        case .payIn: "com.payabli.payIn"
        case .session: "com.payabli.session"
        case .other: "other"
        }
    }
}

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

extension PayabliCurrency: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .usd: "USD"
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

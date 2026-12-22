import Foundation

/// A value every instance of which may be written to the unified log: a name from a closed set the SDK owns,
/// or a summary built only from such names and numbers. Never a type that carries text from a host, a
/// cardholder or the service.
package protocol PayabliLoggable {
    /// The text a log record shows for this value.
    var logDescription: String { get }
}

/// One log record: literal text, numbers, flags, `PayabliLoggable` values and other records, nothing else.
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

    /// Compares two messages by the text the sink would write, so two records built from different values that are
    /// written alike, two card numbers each written `[REDACTED]`, are equal. Only tests compare records.
    ///
    /// - Parameter lhs: one message.
    /// - Parameter rhs: the other message.
    /// - Returns: whether both render the same text.
    package static func == (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> Bool {
        lhs.rendered == rhs.rendered
    }

    /// The fewest digits that make a run a card number's length.
    private static let cardNumberLength = 12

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

        /// - Parameter value: an amount as the SDK holds it, written at six places, rounding half away from zero: one
        ///   made from a `Double` carries binary digits past them, enough to fill the 12-digit check.
        package mutating func appendInterpolation(_ value: Decimal) {
            var given = value
            var rounded = Decimal()
            NSDecimalRound(&rounded, &given, 6, .plain)
            unchecked += "\(rounded)"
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
    }
}

/// A record printed outside the logger, by a debugger, `dump`, `String(describing:)` or a test failure, shows only its
/// checked text.
extension PayabliLogMessage: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String {
        rendered
    }

    package var debugDescription: String {
        "PayabliLogMessage(\(rendered.debugDescription))"
    }

    package var customMirror: Mirror {
        Mirror(self, children: ["rendered": rendered])
    }
}

/// A response code read from the service's answer: 1 to 4 ASCII digits, or an ASCII capital and 4 digits. It is
/// held as numbers, and any other text is written `[unexpected]`. Only decoding an answer makes one.
package struct ResponseCode: Sendable, Equatable, Decodable, PayabliLoggable {
    /// The capital's ASCII value, or 0 when the code has none.
    private let letter: Int
    private let digits: Int
    /// How many digits the code has, or 0 when the text had another shape.
    private let width: Int

    /// A parsed code's numbers: the capital's ASCII value or 0, the digits' value, and their count.
    private struct Parts {
        let letter: Int
        let digits: Int
        let width: Int
    }

    /// Reads the code as the service sends it: text, or a number in the legacy envelope.
    ///
    /// - Parameter decoder: the decoder positioned at the code's value.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try (try? container.decode(Int.self)).map(String.init) ?? container.decode(String.self)
        let parts = Self.parts(of: text)
        letter = parts.letter
        digits = parts.digits
        width = parts.width
    }

    /// Parses the text byte by byte, so only ASCII digits and capitals are read.
    ///
    /// - Parameter text: the code as the answer carried it.
    /// - Returns: the code's numbers, all 0 for another shape.
    private static func parts(of text: String) -> Parts {
        let bytes = Array(text.utf8)
        let isDigit = { (byte: UInt8) in (0x30 ... 0x39).contains(byte) }
        let hasLetter = bytes.count == 5 && (0x41 ... 0x5A).contains(bytes[0])
        let numeral = hasLetter ? Array(bytes.dropFirst()) : bytes
        let hasWidth = hasLetter ? numeral.count == 4 : (1 ... 4).contains(numeral.count)
        guard hasWidth, numeral.allSatisfy(isDigit) else { return Parts(letter: 0, digits: 0, width: 0) }
        let digits = numeral.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        return Parts(letter: hasLetter ? Int(bytes[0]) : 0, digits: digits, width: numeral.count)
    }

    package var logDescription: String {
        guard width > 0 else { return "[unexpected]" }
        let number = String(digits)
        let padded = String(repeating: "0", count: width - number.count) + number
        return letter == 0 ? padded : String(UnicodeScalar(UInt8(letter))) + padded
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
    package var path: String {
        literal.description
    }

    package var logDescription: String {
        path
    }

    /// Compares two routes by their template text.
    ///
    /// - Parameter lhs: one route.
    /// - Parameter rhs: the other route.
    /// - Returns: whether the two templates are the same text.
    package static func == (lhs: RouteTemplate, rhs: RouteTemplate) -> Bool {
        lhs.path == rhs.path
    }
}

// MARK: - The vocabularies Core logs

/// The `NSError` domain of an error, named only when it is one the SDK or the platform defines.
package enum ErrorDomain: Sendable, CaseIterable, PayabliLoggable {
    case url, cocoa, posix, osStatus, cfNetwork, deviceCheck, tapToPay, payIn, session, cancellation, other

    /// Names the domain of an error by comparing it with each known domain's text.
    ///
    /// - Parameter error: the error whose domain is named.
    package init(of error: any Error) {
        let domain = (error as NSError).domain
        self = Self.allCases.first { $0.logDescription == domain } ?? .other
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
        case .cancellation: "Swift.CancellationError"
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

/// A currency a record names, by its ISO 4217 code, or `[unexpected]` for a code no currency here has.
package enum LoggedCurrency: Sendable, CaseIterable, PayabliLoggable {
    case usd
    case unexpected

    package var logDescription: String {
        switch self {
        case .usd: "USD"
        case .unexpected: "[unexpected]"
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

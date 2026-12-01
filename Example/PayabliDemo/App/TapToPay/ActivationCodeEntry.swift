/// The activation code as typed or pasted: at most six ASCII digits, leading zeros kept.
struct ActivationCodeEntry: Equatable, CustomStringConvertible {
    /// How many digits an activation code has.
    static let length = 6

    /// The digits kept, in order.
    let digits: String

    /// Keeps the first six ASCII digits of `text` and drops everything else.
    ///
    /// - Parameter text: What the field holds, typed or pasted.
    init(_ text: String = "") {
        digits = String(text.filter { $0.isASCII && $0.isNumber }.prefix(Self.length))
    }

    /// Whether `text` is an activation code as it stands: six ASCII digits and nothing else.
    ///
    /// - Parameter text: A code from elsewhere, such as the token server.
    /// - Returns: `true` when keeping only its digits would change nothing and leave six.
    static func isCode(_ text: String) -> Bool {
        let entry = Self(text)
        return entry.isComplete && entry.digits == text
    }

    /// Whether the code can be sent.
    var isComplete: Bool {
        digits.count == Self.length
    }

    var description: String {
        "ActivationCodeEntry(\(digits.count) of \(Self.length) digits)"
    }

    /// - Parameter index: A box, from 0.
    /// - Returns: The digit the box shows, or `nil` when nothing has been typed there yet.
    func digit(at index: Int) -> Character? {
        guard index >= 0, index < digits.count else { return nil }
        return digits[digits.index(digits.startIndex, offsetBy: index)]
    }
}

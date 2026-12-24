/// What a service code says about a payment before the answer's status is read. An answer naming neither case is read
/// by its status.
package enum PaymentAnswerCode: Equatable, Sendable {
    case payerRefused(code: String)
    case outcomeOpen(code: String, type: PayabliErrorType)

    /// Reads a code exactly as the service wrote it.
    ///
    /// - Parameter code: the service's code.
    /// - Returns: nil when the code decides nothing about the payment.
    package init?(code: String) {
        if Self.isDecline(code) {
            self = .payerRefused(code: code)
            return
        }
        switch code {
        case "E9005", "E9051":
            self = .payerRefused(code: code)
        case "E9060":
            self = .outcomeOpen(code: code, type: .unknown)
        case "E9999":
            self = .outcomeOpen(code: code, type: .serverError)
        default:
            return nil
        }
    }

    /// Reads the code an answer's body names, whatever its status.
    ///
    /// - Parameter response: the answer to a payment request.
    /// - Returns: nil when the body names no code, or one that decides nothing about the payment.
    package init?(_ response: PayabliResponse) {
        guard let code = serviceCode(of: response) else { return nil }
        self.init(code: code)
    }

    /// Whether a code is one of the approvals, which all start with `A`.
    ///
    /// - Parameter code: the code exactly as the service wrote it.
    /// - Returns: true for an approval; false otherwise.
    package static func isApproval(_ code: String) -> Bool {
        code.hasPrefix("A")
    }

    /// Whether a code is one of the declines, which all start with `D`.
    ///
    /// - Parameter code: the code exactly as the service wrote it.
    /// - Returns: true for a decline; false otherwise.
    package static func isDecline(_ code: String) -> Bool {
        code.hasPrefix("D")
    }

    /// Whether a 401 refuses the payer. A token refresh cannot fix it, and a replay would send the payment again.
    ///
    /// - Parameter response: the answered request.
    /// - Returns: true for a 401 whose code refuses the payer; false otherwise.
    @Sendable
    package static func isPayerRefusalAnswered401(_ response: PayabliResponse) -> Bool {
        guard response.statusCode == 401, case .payerRefused = Self(response) else { return false }
        return true
    }

    /// Whether a 401 leaves the payment's outcome open. A token refresh cannot settle it, and a replay would send the
    /// payment again.
    ///
    /// - Parameter response: the answered request.
    /// - Returns: true for a 401 whose code leaves the outcome open; false otherwise.
    @Sendable
    package static func isOpenOutcomeAnswered401(_ response: PayabliResponse) -> Bool {
        guard response.statusCode == 401, case .outcomeOpen = Self(response) else { return false }
        return true
    }
}

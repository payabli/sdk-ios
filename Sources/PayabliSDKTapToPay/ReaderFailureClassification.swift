import Foundation
#if canImport(ProximityReader)
    import ProximityReader
#endif

/// Which reader failure it was, in terms of what can be done about it. Reported as the `reason` of a failed read.
package enum ReaderFailureKind: String, Sendable {
    /// The reader holds no usable session, and only arming it again fixes that.
    case sessionUnusable = "session_unusable"
    /// The handset has no contactless radio the reader can use.
    case contactlessUnavailable = "contactless_unavailable"
    /// The contactless radio is switched off.
    case contactlessDisabled = "contactless_disabled"
    /// The reader did not answer inside the time it was given.
    case timedOut = "timed_out"
    /// The vendor refused this handset, with a code whose meaning it states.
    case deviceDenied = "device_denied"
    /// The vendor refused this handset with a code whose meaning it has not stated.
    case deviceDeniedUnconfirmed = "device_denied_unconfirmed"
    /// Nothing more specific is known; only the code may say which failure it was.
    case unclassified
}

/// A refusal the card reader's vendor named: the code it sent, and what that code means for the session.
package struct ReaderRefusal: Equatable, Sendable {
    package let kind: ReaderFailureKind
    /// The vendor's code, from a fixed vocabulary. Never the vendor's words.
    package let code: String

    package init(kind: ReaderFailureKind, code: String) {
        self.kind = kind
        self.code = code
    }
}

/// Whether the reader session is gone, or only this read failed.
///
/// A dead session needs a fresh config and a reader re-prepare; a failed read needs neither. The set is
/// Apple's, from `PaymentCardReaderSession.ReadError`; where the type does not survive, only the case name arrives, in text.
///
/// - Parameter error: the failure the read ended with, typed or rebuilt as text.
/// - Returns: whether the session is gone with it.
func readerFailureInvalidatesSession(_ error: Error) -> Bool {
    if case PayabliTTPError.readerDeviceRefused = error {
        // The processor refused the device, and it will refuse the next read the same way until a fresh
        // config arms a new reader session.
        return true
    }
    if case PayabliTTPError.readerSessionExpired = error {
        return true
    }
    #if canImport(ProximityReader)
        if let readError = error as? PaymentCardReaderSession.ReadError {
            return sessionLevelReadErrorNames.contains(String(describing: readError))
        }
    #endif

    let text = failureText(of: error)
    // Whole words, not substrings. No case name contains another today, so this
    // is not fixing a live collision; the text being searched is a human
    // readable description, and matching a name inside prose would be a wider
    // net than intended.
    return text
        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        .contains { sessionLevelReadErrorNames.contains(String($0)) }
}

/// The `ReadError` cases that mean the session is gone. The session survives
/// every other case, including `readerSessionBusy`, `readerSessionNetworkError`,
/// `readCancelled`, `cardReadFailed`, `paymentCardDeclined` and `nfcDisabled`.
private let sessionLevelReadErrorNames: Set<String> = [
    "noReaderSession",
    "readerSessionExpired",
    "readerTokenExpired",
    "readerSessionAuthenticationError"
]

/// The text to match against, preferring the reason carried by the SDK's own
/// error over a generic `localizedDescription`.
///
/// - Parameter error: the failure whose text is matched.
/// - Returns: the SDK error's reason where it carries one, or the failure described generically.
private func failureText(of error: Error) -> String {
    if let ttpError = error as? PayabliTTPError {
        switch ttpError {
        case let .nfcFailed(reason, _),
             let .readerSetupFailed(reason, _):
            return reason
        default:
            return String(describing: ttpError)
        }
    }
    return "\(String(describing: error)) \(error.localizedDescription)"
}

import CryptoKit
import Foundation

/// What the events of one payment's attempts share: the first 16 bytes of the SHA-256 digest of the payment's
/// idempotency key, as 22 characters of unpadded base64url. The key itself is not kept.
///
/// Its descriptions and mirror leave the value out, so it reaches no assertion failure or crash report.
package struct TelemetryPaymentCorrelator: Sendable, Equatable {
    /// The correlator as the event carries it.
    package let value: String

    /// - Parameter key: the idempotency key every attempt of the payment sends.
    package init(idempotencyKey key: String) {
        let digest = Data(SHA256.hash(data: Data(key.utf8)).prefix(16))
        value = digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension TelemetryPaymentCorrelator: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The type's name alone: the value is left out.
    package var description: String {
        "TelemetryPaymentCorrelator(<redacted>)"
    }

    /// What `String(reflecting:)` prints: the same as ``description``.
    package var debugDescription: String {
        description
    }

    /// What `dump` and `po` show: nothing of the value.
    package var customMirror: Mirror {
        Mirror(self, children: [:], displayStyle: .struct)
    }
}

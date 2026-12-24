import CryptoKit
import Foundation

/// What the events of one payment's attempts share: the first 16 bytes of the SHA-256 digest of the payment's
/// idempotency key, as 22 characters of unpadded base64url. The key itself is not kept.
package struct TelemetryPaymentCorrelator: Sendable, Equatable {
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

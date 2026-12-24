import Foundation

// MARK: - Legacy "isSuccess / responseData" envelope

//
// Used by the `/api/v2/device/...` family (attestation, activation) and by
// `/api/v2/device/taptopay/config/{entry}`. Business-level failures come back
// as HTTP 200 + `isSuccess: false` with the reason carried inside
// `responseData.resultCode` / `resultText`, so every caller has to peek at
// `isSuccess` before committing to a full decode.
//
// The `PayabliV2Envelope` (below) is a different shape used by the MoneyIn
// APIs. Don't conflate them.

/// Envelope types and helpers shared by all "legacy" Payabli endpoints that
/// surface business-level failures as HTTP 200 + `isSuccess: false`.
///
/// ```swift
/// if let (code, reason) = PayabliEnvelope.declineOutcome(from: body) {
///     // Decline path — caller maps `code` to the domain-specific error.
/// } else {
///     let success = try decoder.decode(
///         PayabliEnvelope.Success<MyPayload>.self, from: body
///     )
///     ...
/// }
/// ```
package enum PayabliEnvelope {
    /// Thin "peek" of the response body: only `isSuccess` and the top-level
    /// `responseText`. Used to decide between the success and decline decodes
    /// without committing to the full payload shape.
    package struct Status: Decodable, Sendable {
        package let isSuccess: Bool?
        package let responseText: String?
    }

    /// `responseData.resultCode` / `responseData.resultText` on decline.
    package struct DeclinePayload: Decodable, Sendable {
        package let resultCode: Int?
        package let resultText: String?
    }

    /// Wrapper that pulls the `DeclinePayload` out of `responseData` on
    /// `isSuccess == false`.
    package struct DeclineEnvelope: Decodable, Sendable {
        package let responseData: DeclinePayload?
    }

    /// Wrapper that pulls the endpoint-specific payload out of `responseData`
    /// on `isSuccess == true`.
    package struct Success<Payload: Decodable>: Decodable {
        package let responseData: Payload?
    }

    /// Placeholder payload for endpoints that return no success body (e.g.
    /// `/attest` just returns `isSuccess: true`).
    package struct EmptyPayload: Decodable, Sendable {}

    /// Reads `(code, reason)` from a decline body: HTTP 200 with `isSuccess == false`.
    /// `reason` falls back through decline text → top-level `responseText` → `"server declined"`, so
    /// it is never empty.
    ///
    /// - Parameter data: the response body to peek at, decoded with `try?` so a malformed one reads as nil.
    /// - Parameter decoder: the decoder the peeks run through.
    /// - Returns: the decline's code and reason, or `nil` when the body reads as a success.
    package static func declineOutcome(
        from data: Data,
        decoder: JSONDecoder = JSONDecoder()
    ) -> (code: Int?, reason: String)? {
        guard
            let status = try? decoder.decode(Status.self, from: data),
            status.isSuccess == false
        else {
            return nil
        }
        let decline = try? decoder.decode(DeclineEnvelope.self, from: data)
        let reason = decline?.responseData?.resultText
            ?? status.responseText
            ?? "server declined"
        return (decline?.responseData?.resultCode, reason)
    }
}

// MARK: - MoneyIn v2 envelope

/// v2 response envelope used by MoneyIn APIs: `code`, `reason`, `explanation`, `action` and `data`.
/// The answer's `token` field is not read, whatever its type.
package struct PayabliV2Envelope<Data: Decodable>: Decodable {
    package let code: String
    package let reason: String?
    package let explanation: String?
    package let action: String?
    package let data: Data?

    package init(
        code: String,
        reason: String? = nil,
        explanation: String? = nil,
        action: String? = nil,
        data: Data? = nil
    ) {
        self.code = code
        self.reason = reason
        self.explanation = explanation
        self.action = action
        self.data = data
    }

    package var isApproved: Bool {
        PaymentAnswerCode.isApproval(code)
    }

    package var isDeclined: Bool {
        PaymentAnswerCode.isDecline(code)
    }
}

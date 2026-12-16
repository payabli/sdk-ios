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
/// Success is `code.hasPrefix("A")`. An envelope-level `token` field is not read: every authenticated
/// request reuses the access token held by `PayabliAuth`.
package struct PayabliV2Envelope<Data: Decodable>: Decodable {
    package let code: String
    /// The same code as a record may show it.
    package let loggedCode: ResponseCode
    package let reason: String?
    package let explanation: String?
    package let action: String?
    package let data: Data?

    private enum CodingKeys: String, CodingKey {
        case code, reason, explanation, action, data
    }

    /// Reads the envelope, and its code a second time as a record may show it.
    ///
    /// - Parameter decoder: the decoder positioned at the envelope.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(String.self, forKey: .code)
        loggedCode = try container.decode(ResponseCode.self, forKey: .code)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation)
        action = try container.decodeIfPresent(String.self, forKey: .action)
        data = try container.decodeIfPresent(Data.self, forKey: .data)
    }

    /// `true` if `code` starts with `"A"` (Approved family).
    package var isApproved: Bool {
        code.hasPrefix("A")
    }

    /// `true` if `code` starts with `"D"` (Declined family).
    package var isDeclined: Bool {
        code.hasPrefix("D")
    }
}

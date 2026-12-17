import Foundation

/// A pending HTTP request. `PayabliService` resolves it against the environment's base URL and runs the decoration
/// chain, which sets the credential over any `Authorization` header set here. A log names the request by its `route`
/// template, or `[REDACTED]` without one, never by its `path`, which can carry an identifier.
package struct PayabliRequest: Sendable {
    package static let contentTypeHeader = "Content-Type"
    package static let applicationJSON = "application/json"

    package let method: HTTPMethod
    package let path: String
    package let route: RouteTemplate?
    package let query: [URLQueryItem]
    package let headers: [String: String]
    package let body: Data?
    /// Whether a refused answer refuses this caller rather than its credential. True means the answer is
    /// returned as it arrived, with no refresh and no replay.
    package let isCallerRefusal: @Sendable (PayabliResponse) -> Bool
    /// Whether an answer leaves the outcome open, so the request may have run. True means the answer is returned as it
    /// arrived, with no refresh and no replay, and the send stays marked as one that may have run.
    package let isOpenOutcome: @Sendable (PayabliResponse) -> Bool
    /// Whether this request is bound to the exact credential it carries. True means recovery is skipped and a refusal
    /// reaches the caller as it arrived.
    package let isCredentialPinned: Bool
    /// Whether this request is sent only on a credential already held. True means it never starts a call to the
    /// host's token provider: with none held, a mint in flight or the session finished, it is refused with
    /// `missingToken` and nothing is sent.
    package let sendsOnHeldCredentialOnly: Bool

    package init(
        method: HTTPMethod,
        path: String,
        route: RouteTemplate? = nil,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil,
        isCallerRefusal: @escaping @Sendable (PayabliResponse) -> Bool = { _ in false },
        isOpenOutcome: @escaping @Sendable (PayabliResponse) -> Bool = { _ in false },
        isCredentialPinned: Bool = false,
        sendsOnHeldCredentialOnly: Bool = false
    ) {
        self.method = method
        self.path = path
        self.route = route
        self.query = query
        self.headers = headers
        self.body = body
        self.isCallerRefusal = isCallerRefusal
        self.isOpenOutcome = isOpenOutcome
        self.isCredentialPinned = isCredentialPinned
        self.sendsOnHeldCredentialOnly = sendsOnHeldCredentialOnly
    }

    /// Convenience for JSON POSTs with a `Content-Type: application/json` header.
    ///
    /// - Parameter method: the request's HTTP method, `POST` for the usual JSON send.
    /// - Parameter path: the route path, resolved against the environment's base URL.
    /// - Parameter route: the route as a template, the form a log names the request by.
    /// - Parameter query: the query items appended to the path.
    /// - Parameter headers: the request's own headers, where a `Content-Type` spelled exactly is replaced by the JSON one.
    /// - Parameter jsonBody: the body value, encoded as JSON with ISO-8601 dates.
    /// - Parameter isCallerRefusal: whether a refused answer refuses this caller rather than its
    ///   credential, so it is returned as it arrived with no refresh and no replay.
    /// - Parameter isOpenOutcome: whether an answer leaves the outcome open, so it is returned unrecovered and marked.
    /// - Parameter isCredentialPinned: whether the request is bound to the exact credential it carries, so recovery
    ///   is skipped and a refusal reaches the caller as it arrived.
    /// - Parameter sendsOnHeldCredentialOnly: whether the request goes out only on a token already held.
    /// - Returns: the assembled request, ready for the decoration chain.
    package static func json(
        method: HTTPMethod,
        path: String,
        route: RouteTemplate? = nil,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        jsonBody: some Encodable,
        isCallerRefusal: @escaping @Sendable (PayabliResponse) -> Bool = { _ in false },
        isOpenOutcome: @escaping @Sendable (PayabliResponse) -> Bool = { _ in false },
        isCredentialPinned: Bool = false,
        sendsOnHeldCredentialOnly: Bool = false
    ) throws -> PayabliRequest {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let body = try encoder.encode(jsonBody)
        var mergedHeaders = headers
        mergedHeaders[contentTypeHeader] = applicationJSON
        return PayabliRequest(
            method: method,
            path: path,
            route: route,
            query: query,
            headers: mergedHeaders,
            body: body,
            isCallerRefusal: isCallerRefusal,
            isOpenOutcome: isOpenOutcome,
            isCredentialPinned: isCredentialPinned,
            sendsOnHeldCredentialOnly: sendsOnHeldCredentialOnly
        )
    }
}

extension PayabliRequest: CustomStringConvertible, CustomReflectable {
    /// The method and the route template. The headers carry the credential once the chain has run and the body can
    /// carry card data, and this type reaches assertion failures and crash reports without passing the logger.
    package var description: String {
        "PayabliRequest(method: \(method.rawValue), route: \(routeText))"
    }

    /// What `dump` and a debugger show: the same two values.
    package var customMirror: Mirror {
        Mirror(self, children: ["method": method.rawValue, "route": routeText], displayStyle: .struct)
    }

    private var routeText: String {
        route?.path ?? "[REDACTED]"
    }
}

import Foundation

/// HTTP client for Payabli APIs.
///
/// The decoration chain is built in the initializer and applied as the first statement of `perform`,
/// so every request through this type is decorated. `AuthenticatedTransport` wraps this and adds 401
/// recovery; a request that skips that wrapper still carries its credential.
///
/// A non-2xx answer is mapped by ``mapPayabliHTTPError``, which states the statuses it reads and what
/// each one becomes.
package final class PayabliService: PayabliTransport, Sendable {
    private let baseURL: URL
    private let session: URLSession
    private let logger: PayabliLogger
    private let decorations: [any PayabliRequestDecoration]

    /// Default per-request timeout, in seconds; tokenization calls are bounded by it.
    package static let defaultRequestTimeout: TimeInterval = 10

    /// The most one exchange may take end to end, in seconds, however slowly its bytes arrive.
    package static let wholeCallTimeout: TimeInterval = defaultRequestTimeout * 3

    /// The only way to build a transport outside this module.
    /// There is no initializer that takes a chain, so every transport carries the one the factory
    /// builds.
    ///
    /// - Parameter environment: the environment whose base URL every request resolves against.
    /// - Parameter readToken: reads the bearer for the chain, once per request so a rotation needs no cache invalidated.
    /// - Parameter readHeldToken: reads the bearer already held, without minting, for a request that requires one.
    /// - Parameter client: the facts the client header carries.
    /// - Parameter session: the `URLSession` to send on, or the SDK's own when nil.
    convenience init(
        environment: PayabliEnvironment,
        readToken: @escaping @Sendable () async throws -> String,
        readHeldToken: @escaping @Sendable () async -> String?,
        client: ClientFacts,
        session: URLSession? = nil
    ) {
        self.init(
            environment: environment,
            decorations: RequestDecorationFactory.chain(readToken: readToken, readHeldToken: readHeldToken, client: client),
            session: session,
            logger: PayabliLogger(category: .network)
        )
    }

    private init(
        environment: PayabliEnvironment,
        decorations: [any PayabliRequestDecoration],
        session: URLSession?,
        logger: PayabliLogger
    ) {
        self.baseURL = environment.baseURL
        self.session = session ?? Self.makeDefaultSession()
        self.logger = logger
        self.decorations = decorations
    }

    /// Builds a transport carrying the shipping chain, with the caller's logger.
    /// Internal, so it widens what a test can construct and not what production can.
    ///
    /// - Parameter environment: the environment whose base URL every request resolves against.
    /// - Parameter readToken: reads the bearer for the chain, once per request.
    /// - Parameter readHeldToken: reads the bearer already held, without minting, for a request that requires one.
    /// - Parameter client: the facts the client header carries.
    /// - Parameter session: the `URLSession` to send on, or the SDK's own when nil.
    /// - Parameter logger: where this transport reports its sends, so a test reads what it logged.
    /// - Returns: the transport carrying the shipping chain, the one the public initializer builds.
    static func makeWithChain(
        environment: PayabliEnvironment,
        readToken: @escaping @Sendable () async throws -> String,
        readHeldToken: @escaping @Sendable () async -> String?,
        client: ClientFacts = .none,
        session: URLSession? = nil,
        logger: PayabliLogger
    ) -> PayabliService {
        PayabliService(
            environment: environment,
            decorations: RequestDecorationFactory.chain(readToken: readToken, readHeldToken: readHeldToken, client: client),
            session: session,
            logger: logger
        )
    }

    /// Builds a transport with a caller-supplied chain, for a test that needs a specific one.
    ///
    /// Internal, so it widens what a test can construct and not what production can. Not for a
    /// shipping code path.
    ///
    /// - Parameter environment: the environment whose base URL every request resolves against.
    /// - Parameter decorations: the chain to apply to every request, the caller's own.
    /// - Parameter session: the `URLSession` to send on, or the SDK's own when nil.
    /// - Parameter logger: where this transport reports its sends.
    /// - Returns: the transport running the caller's chain.
    static func makeWithDecorations(
        environment: PayabliEnvironment,
        decorations: [any PayabliRequestDecoration],
        session: URLSession? = nil,
        logger: PayabliLogger
    ) -> PayabliService {
        PayabliService(
            environment: environment,
            decorations: decorations,
            session: session,
            logger: logger
        )
    }

    static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = defaultRequestTimeout
        config.timeoutIntervalForResource = wholeCallTimeout
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    /// Performs an HTTP request. Returns the raw response; throws for transport
    /// failures or non-decodable responses.
    /// Callers needing envelope decoding use `performV2` instead.
    ///
    /// - Parameter request: the request to decorate, resolve against the base URL, and send.
    /// - Returns: the raw response, its status and body uninterpreted.
    package func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        // First statement, so no path through this method skips decoration.
        let decorated = try await PayabliSendMark.$current.withValue(nil) { try await decorations.applyTo(request) }
        let urlRequest = try buildURLRequest(decorated)
        let route: RouteTemplate = decorated.route ?? "[REDACTED]"
        logger.debug("→ \(decorated.method) \(route)")
        try Task.checkCancellation()
        PayabliSendMark.current?.set()

        do {
            let (data, urlResponse) = try await session.data(for: urlRequest)
            guard let http = urlResponse as? HTTPURLResponse else {
                throw PayabliGenericError(
                    type: .networkError,
                    reason: "Non-HTTP response"
                )
            }

            let headers = (http.allHeaderFields as? [String: String]) ?? [:]
            logger.debug("← \(decorated.method) \(route) [\(http.statusCode)]")

            return PayabliResponse(
                statusCode: http.statusCode,
                headers: headers,
                body: data
            )
        } catch let error as PayabliGenericError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            // `URLSession` reports a cancelled task this way. Wrapping it as a network failure would make
            // it retryable, so a caller who cancelled a charge would have it sent again and be told the
            // network failed. Cancellation is not a failure of the request.
            throw CancellationError()
        } catch {
            // The domain and code only: a description is system wording and can quote the failing URL.
            let failure = error as NSError
            logger.error("Network error on \(route): \(ErrorDomain(of: error)) \(failure.code)")
            throw PayabliGenericError(
                type: .networkError,
                reason: "Network request failed",
                underlying: error
            )
        }
    }

    /// Performs a request and decodes a v2 (MoneyIn) envelope.
    ///
    /// - Parameter request: the request to send.
    /// - Parameter decoding: the type the envelope's `data` decodes as.
    /// - Returns: the v2 envelope, decoded after a non-2xx answer became a typed error.
    package func performV2<T: Decodable & Sendable>(
        _ request: PayabliRequest,
        decoding: T.Type
    ) async throws -> PayabliV2Envelope<T> {
        let response = try await perform(request)
        try mapHTTPError(response: response)
        return try decodePayabliV2Envelope(T.self, from: response)
    }

    // MARK: - Internals

    private func buildURLRequest(_ request: PayabliRequest) throws -> URLRequest {
        // The path arrives percent-encoded, so it is joined as text and parsed as encoded. Both
        // `appendingPathComponent` and `URLComponents.path` encode its `%` a second time, which
        // turns an encoded separator inside a value from `%2F` into `%252F` and names a different
        // resource than the caller asked for.
        var base = baseURL.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        let tail = request.path.hasPrefix("/") ? request.path : "/" + request.path
        guard var components = URLComponents(string: base + tail) else {
            throw PayabliGenericError(type: .invalidConfiguration, reason: "Invalid URL")
        }
        if !request.query.isEmpty {
            components.queryItems = request.query
        }
        guard let url = components.url else {
            throw PayabliGenericError(type: .invalidConfiguration, reason: "Invalid URL")
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method.rawValue
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        urlRequest.httpBody = request.body
        return urlRequest
    }

    /// Maps a non-2xx `PayabliResponse` to a typed error. No-op for 2xx.
    /// Callers that decode responses manually (e.g. attestation endpoints
    /// that return a non-v2 envelope) should invoke this before decoding.
    ///
    /// - Parameter response: the answered response, whose status fixes the classification.
    package func mapHTTPError(response: PayabliResponse) throws {
        try mapPayabliHTTPError(response: response)
    }
}

// MARK: - Shared HTTP error mapping

/// Maps a non-2xx `PayabliResponse` to a typed error. No-op for 2xx.
/// The status fixes the classification; the body only decides how many fields get filled.
///
/// - Parameter response: the answered response, whose status fixes the error: 400 validation, 401 token expiry, 402 decline,
///   403 permission, 408 network, 409 conflict, 410 session burned, 429 rate limit, at or above 500 server, any other unknown.
/// - Parameter override: answers one status with a component-specific error of its own, or nil for the standard mapping.
package func mapPayabliHTTPError(
    response: PayabliResponse,
    override: ((Int) -> (any Error)?)? = nil
) throws {
    guard !response.isSuccessful else { return }

    // Component-specific override takes priority.
    if let customError = override?(response.statusCode) {
        throw customError
    }

    let decoder = JSONDecoder()
    let status = response.statusCode
    // One read of the body's `code` for every arm, so a body the typed shape cannot read costs only that shape.
    let rawCode = serviceCode(of: response)

    switch status {
    case 400:
        let validation = (try? decoder.decode(PayabliValidationError.self, from: response.body))
            ?? PayabliValidationError(httpStatus: status)
        throw PayabliPaymentError.validation(validation.carrying(httpStatus: status, rawCode: rawCode))

    case 401:
        throw PayabliGenericError(type: .tokenExpired, reason: "Unauthorized (401)", httpStatus: status, rawCode: rawCode)

    case 402:
        let decline = (try? decoder.decode(PayabliDeclineError.self, from: response.body))
            ?? PayabliDeclineError()
        let loggedCode = (try? decoder.decode(ErrorCodeBody.self, from: response.body))?.logged
        throw PayabliPaymentError.decline(decline.carrying(httpStatus: status, rawCode: rawCode, loggedCode: loggedCode))

    case 403:
        throw PayabliGenericError(type: .permissionDenied, reason: "Forbidden (403)", httpStatus: status, rawCode: rawCode)

    case 408:
        // RFC 9110 Section 15.5.9: the server did not receive a complete request in time and "the client
        // MAY repeat the request without modifications at any later time". Retryable, and classified as a
        // network failure because that is what it is: the request did not arrive, so nothing ran.
        throw PayabliGenericError(
            type: .networkError,
            reason: "Request timeout (408)",
            httpStatus: status,
            rawCode: rawCode
        )

    case 409:
        throw PayabliGenericError(type: .conflict, reason: "Conflict (409)", httpStatus: status, rawCode: rawCode)

    case 410:
        throw PayabliGenericError(type: .sessionBurned, reason: "Session burned (410)", httpStatus: status, rawCode: rawCode)

    case 429:
        throw PayabliRateLimitError(
            retryAfter: RetryAfterHeader.value(from: response),
            httpStatus: status,
            rawCode: rawCode
        )

    // Everything at or above 500, including the 6xx and up a proxy or a library may invent. RFC 9110
    // Section 15: "A client that receives a response with an invalid status code SHOULD process the
    // response as if it had a 5xx (Server Error) status code." Do not narrow this to 500...599.
    case 500...:
        let server = (try? decoder.decode(PayabliServerError.self, from: response.body))
            ?? PayabliServerError()
        throw PayabliPaymentError.server(
            server.carrying(
                httpStatus: status,
                rawCode: rawCode,
                retryAfter: RetryAfterHeader.value(from: response)
            )
        )

    default:
        throw PayabliGenericError(
            type: .unknown,
            reason: "HTTP \(status)",
            httpStatus: status,
            rawCode: rawCode
        )
    }
}

/// The code the service named in a response's body, read as ``mapPayabliHTTPError(response:override:)`` reads it.
///
/// - Parameter response: the answer whose body is read.
/// - Returns: the body's `code`, else the older envelope's `responseCode` as text, or nil when it names neither.
package func serviceCode(of response: PayabliResponse) -> String? {
    (try? JSONDecoder().decode(ErrorCodeBody.self, from: response.body))?.code
}

/// The code of a response that refuses the payer, `E9005` or `E9051`. The service sends either at a status that reads
/// as a refusal of the request, so the code decides and the status does not.
///
/// - Parameter response: the answer whose body is read.
/// - Returns: the refusal's code, or nil when the body names neither.
package func payerRefusalCode(of response: PayabliResponse) -> String? {
    guard let code = serviceCode(of: response), ["E9005", "E9051"].contains(code) else { return nil }
    return code
}

/// Whether a 401 refuses the payer rather than the token, which a refresh cannot fix and a replay would send
/// again. A payment request declares it as its caller's refusal.
///
/// - Parameter response: the answered request.
/// - Returns: true for a 401 whose body names a payer refusal; false otherwise.
@Sendable
package func isPayerRefusalAnswered401(_ response: PayabliResponse) -> Bool {
    response.statusCode == 401 && payerRefusalCode(of: response) != nil
}

private let openOutcomeCodes: [String: PayabliErrorType] = ["E9060": .unknown, "E9999": .serverError]

/// The open outcome a service code reports: `E9060` is a processor timeout and `E9999` an answer the service could
/// not read, and either way the payment may have been taken.
///
/// - Parameter code: the code exactly as the service wrote it.
/// - Returns: `.unknown` or `.serverError` when the code leaves the outcome open; otherwise nil.
package func openOutcomeType(code: String) -> PayabliErrorType? {
    openOutcomeCodes[code]
}

/// The open outcome a response's code reports, whatever its status.
///
/// - Parameter response: the answer whose body is read.
/// - Returns: `.unknown` or `.serverError` when its code leaves the outcome open; otherwise nil.
package func openOutcomeType(of response: PayabliResponse) -> PayabliErrorType? {
    serviceCode(of: response).flatMap(openOutcomeType(code:))
}

/// Whether a response's code leaves the payment's outcome open, whatever its status.
///
/// - Parameter response: the answered request.
/// - Returns: true when its code is one that leaves the outcome open.
@Sendable
package func carriesOpenOutcomeCode(_ response: PayabliResponse) -> Bool {
    openOutcomeType(of: response) != nil
}

/// Whether an answer is read as refusing the request's idempotency key rather than the payment: a `409` that does not
/// name the earlier payment at `responseData.referenceId`, or a `422`. A payer refusal or an open-outcome code is not.
///
/// - Parameter response: the answer to a money-moving request.
/// - Returns: true when the answer refuses the key.
package func refusesTheKey(_ response: PayabliResponse) -> Bool {
    guard payerRefusalCode(of: response) == nil, !carriesOpenOutcomeCode(response) else { return false }
    switch response.statusCode {
    case 409:
        return !namesEarlierPayment(response)
    case 422:
        return true
    default:
        return false
    }
}

/// Whether a refused answer names the earlier payment at `responseData.referenceId`.
///
/// - Parameter response: the refused answer.
/// - Returns: true when that field is a string that is not blank.
private func namesEarlierPayment(_ response: PayabliResponse) -> Bool {
    let named = (try? JSONDecoder().decode(EarlierPaymentBody.self, from: response.body))?.responseData?.referenceId
    return named.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
}

/// The one field that names the earlier payment, each level decoded on its own.
private struct EarlierPaymentBody: Decodable {
    let responseData: EarlierPaymentReference?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        responseData = try? container.decodeIfPresent(EarlierPaymentReference.self, forKey: .responseData)
    }

    private enum CodingKeys: String, CodingKey {
        case responseData
    }
}

/// The `responseData` level of ``EarlierPaymentBody``.
private struct EarlierPaymentReference: Decodable {
    let referenceId: String?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        referenceId = try? container.decodeIfPresent(String.self, forKey: .referenceId)
    }

    private enum CodingKeys: String, CodingKey {
        case referenceId
    }
}

/// Whether a 401 leaves the payment's outcome open, which a refresh cannot settle and a replay would send again. A
/// payment request declares it as its open outcome.
///
/// - Parameter response: the answered request.
/// - Returns: true for a 401 whose code leaves the outcome open; false otherwise.
@Sendable
package func isOpenOutcomeAnswered401(_ response: PayabliResponse) -> Bool {
    response.statusCode == 401 && carriesOpenOutcomeCode(response)
}

/// The service's code, read apart from the typed shapes: the body's `code`, else the older envelope's integer
/// `responseCode`, quoted or not, as text. `logged` is read from the same field and form as `code`, and is nil where
/// that form writes `code` differently from the answer's text, so a record never names a code other than `code`.
private struct ErrorCodeBody: Decodable {
    let code: String?
    let logged: ResponseCode?

    private enum CodingKeys: String, CodingKey {
        case code
        case responseCode
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let named = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? nil {
            code = named
            logged = try? container.decode(ResponseCode.self, forKey: .code)
        } else if let number = (try? container.decodeIfPresent(Int.self, forKey: .responseCode)) ?? nil {
            code = String(number)
            logged = try? container.decode(ResponseCode.self, forKey: .responseCode)
        } else if let quoted = (try? container.decodeIfPresent(String.self, forKey: .responseCode)) ?? nil,
                  let number = Int(quoted)
        {
            code = String(number)
            logged = String(number) == quoted ? try? container.decode(ResponseCode.self, forKey: .responseCode) : nil
        } else {
            code = nil
            logged = nil
        }
    }
}

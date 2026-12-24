import Foundation
import PayabliSDKCore

/// HTTP client for v2 MoneyIn transaction endpoints.
///
/// It builds requests and reads responses. The credential is attached by the chain inside the
/// transport, so nothing here holds a token or a token source.
final class PayInPaymentFlowClient: Sendable {
    private let transport: any PayabliTransport

    init(transport: any PayabliTransport) {
        self.transport = transport
    }

    func capture(
        entryPoint: String,
        request: PayabliPayInRequest,
        idempotencyKey: String
    ) async throws -> PayabliPayInResult {
        try await performTransaction(
            route: PayInRoutes.capture,
            entryPoint: entryPoint,
            request: request,
            idempotencyKey: idempotencyKey,
            allowsACHValidation: true
        )
    }

    func authorize(
        entryPoint: String,
        request: PayabliPayInRequest,
        idempotencyKey: String
    ) async throws -> PayabliPayInResult {
        guard request.paymentMethod.isAuthorizable else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.paymentMethod, reason: "This payment method cannot be authorized.")
        }
        return try await performTransaction(
            route: PayInRoutes.authorize,
            entryPoint: entryPoint,
            request: request,
            idempotencyKey: idempotencyKey,
            allowsACHValidation: false
        )
    }

    func captureAuthorized(
        _ request: PayabliPayInAuthorizedRequest,
        idempotencyKey: String
    ) async throws -> PayabliPayInResult {
        let transId = request.transId.payabliCaptureTrimmed
        guard !transId.isEmpty else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.transId, reason: "Transaction ID is required.")
        }
        try request.paymentDetails.validate()

        let body = try PayInPaymentFlowJSONBody.encode(AuthorizedCaptureBody(paymentDetails: request.paymentDetails))
        let payabliRequest = try buildRequest(
            path: PercentEncoding.path(from: PayInRoutes.captureAuthorized, segment: PercentEncoding.segment(transId)),
            route: PayInRoutes.captureAuthorized,
            query: [],
            idempotencyKey: idempotencyKey,
            body: body,
            isCallerRefusal: PaymentAnswerCode.isPayerRefusalAnswered401
        )
        // Whether a key went out, not which one: nothing reports a key, and `perform` needs only to
        // know that this route carries one so a failure that leaves the outcome open says so.
        return try await perform(payabliRequest, carriesKey: payabliRequest.headers[payabliIdempotencyKeyHeader] != nil)
    }

    /// Reverses a transaction, releasing an authorization's hold or undoing a capture that has not
    /// settled.
    ///
    /// The route carries the identifier in its path and takes no body, so there is no partial void.
    ///
    /// - Parameter transId: the transaction to reverse, as ``PayabliPayInTransaction/paymentTransId`` reported it.
    /// - Parameter idempotencyKey: the key to carry as the `idempotencyKey` header, trimmed before it is set.
    /// - Returns: the result the service sent.
    func void(
        transId: String,
        idempotencyKey: String
    ) async throws -> PayabliPayInResult {
        let transId = transId.payabliCaptureTrimmed
        guard !transId.isEmpty else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.transId, reason: "Transaction ID is required.")
        }
        // `.` and `..` are unreserved, so the encoder passes them through and the path would name another route.
        guard transId != ".", transId != ".." else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.transId, reason: "Transaction ID is required.")
        }

        let payabliRequest = try buildRequest(
            path: PercentEncoding.path(from: PayInRoutes.void, segment: PercentEncoding.segment(transId)),
            route: PayInRoutes.void,
            query: [],
            idempotencyKey: idempotencyKey
        )
        // Whether a key went out, not which one: nothing reports a key, and `perform` needs only to
        // know that this route carries one so a failure that leaves the outcome open says so.
        return try await perform(payabliRequest, carriesKey: payabliRequest.headers[payabliIdempotencyKeyHeader] != nil)
    }

    /// Reads a transaction back by its identifier.
    ///
    /// Moves no money, so it sends no key and a failure arrives as itself, never as an unknown outcome.
    ///
    /// - Parameter transId: the transaction to read.
    /// - Returns: the transaction, carrying only the fields ``TransactionDetailsRecord`` reads.
    func details(transId: String) async throws -> PayabliPayInTransaction {
        let transId = transId.payabliCaptureTrimmed
        guard !transId.isEmpty, transId != ".", transId != ".." else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.transId, reason: "Transaction ID is required.")
        }
        let request = PayabliRequest(
            method: .get,
            path: PercentEncoding.path(from: PayInRoutes.read, segment: PercentEncoding.segment(transId)),
            route: PayInRoutes.read,
            isCallerRefusal: { $0.statusCode == 401 && Self.legacyCode(of: $0) == Self.callerMayNotRead }
        )
        let response = try await transport.perform(request)
        return try Self.decodeDetails(from: response, asked: transId)
    }

    /// The code a details refusal carries when the transaction is under a paypoint this caller may not read.
    private static let callerMayNotRead = 9001
    /// The code a details refusal carries when no transaction is visible under the identifier.
    private static let noSuchTransaction = 7001

    private static func decodeDetails(
        from response: PayabliResponse,
        asked transId: String
    ) throws -> PayabliPayInTransaction {
        switch (response.statusCode, legacyCode(of: response)) {
        case (401, callerMayNotRead):
            throw catalogRefusal(.permissionDenied, answeredBy: response)
        case (400, noSuchTransaction):
            throw catalogRefusal(.transactionNotFound, answeredBy: response)
        default:
            try mapPayabliHTTPError(response: response)
        }
        // The decoding error is not attached: it quotes the body it rejected.
        guard let record = try? JSONDecoder().decode(TransactionDetailsRecord.self, from: response.body) else {
            throw PayabliGenericError(
                type: .decodingError,
                reason: "Failed to decode the transaction",
                httpStatus: response.statusCode,
                rawCode: nil
            )
        }
        guard record.paymentTransId == transId else {
            throw PayabliGenericError(
                type: .decodingError,
                reason: "The answer names a different transaction",
                httpStatus: response.statusCode,
                rawCode: nil
            )
        }
        return record.transaction
    }

    /// A refusal whose reason is the catalog's own text for `type`, so every platform words it the same.
    ///
    /// - Parameter type: the refusal's type, which picks the catalog's text.
    /// - Parameter response: the refusing answer, whose status and code the refusal carries.
    /// - Returns: the refusal, carrying the catalog's text as its reason.
    private static func catalogRefusal(
        _ type: PayabliErrorType,
        answeredBy response: PayabliResponse
    ) -> PayabliGenericError {
        PayabliGenericError(
            type: type,
            reason: PayabliGenericError(type: type, reason: "").message,
            httpStatus: response.statusCode,
            rawCode: serviceCode(of: response) ?? legacyCode(of: response).map(String.init)
        )
    }

    /// The numeric `responseCode` of the older envelope, or `nil` when the body carries none.
    ///
    /// - Parameter response: the answer being classified, whose body is read for the code.
    /// - Returns: the numeric `responseCode`, or nil when the body carries none.
    private static func legacyCode(of response: PayabliResponse) -> Int? {
        try? JSONDecoder().decode(LegacyRefusal.self, from: response.body).responseCode
    }

    private func performTransaction(
        route: String,
        entryPoint: String,
        request: PayabliPayInRequest,
        idempotencyKey: String,
        allowsACHValidation: Bool
    ) async throws -> PayabliPayInResult {
        let entry = entryPoint.payabliCaptureTrimmed
        guard !entry.isEmpty else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.entryPoint, reason: "Entrypoint is required.")
        }
        try request.paymentDetails.validate()
        try request.paymentMethod.validate(request.options.validation)

        var body = Data()
        let result: PayabliPayInResult
        do {
            body = try encodedTransactionBody(entry: entry, request: request)
            let payabliRequest = try buildRequest(
                path: route,
                route: route,
                query: request.queryItems(allowsACHValidation: allowsACHValidation),
                idempotencyKey: idempotencyKey,
                body: body,
                isCallerRefusal: PaymentAnswerCode.isPayerRefusalAnswered401
            )
            result = try await perform(
                payabliRequest,
                carriesKey: payabliRequest.headers[payabliIdempotencyKeyHeader] != nil
            )
        } catch {
            PayInBodyWriter.wipe(&body)
            throw error
        }
        PayInBodyWriter.wipe(&body)
        return result
    }

    /// The transaction body: everything the request carries, encoded deterministically, with the
    /// method's own bytes spliced in as the last member. The method is written straight out of its
    /// buffers, so its digits never become a `String`.
    ///
    /// - Parameter entry: the paypoint's entry point, already trimmed.
    /// - Parameter request: the payment to encode.
    /// - Returns: the request body, for the caller to overwrite once the request has been written.
    private func encodedTransactionBody(entry: String, request: PayabliPayInRequest) throws -> Data {
        try PayInBodyWriter.splice(
            outer: PayInPaymentFlowJSONBody.encode(TransactionRequestBody(
                accountId: request.options.accountId?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                customerData: request.options.customerData,
                entryPoint: entry,
                ipaddress: request.options.ipAddress?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                orderDescription: request.options.orderDescription?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                orderId: request.options.orderId?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                paymentDetails: request.paymentDetails,
                source: request.options.source?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                subdomain: request.options.subdomain?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty,
                subscriptionId: request.options.subscriptionId
            )),
            fragment: try PayInBodyWriter.captureFragment(request.paymentMethod)
        )
    }

    /// Builds the request. The transport's chain attaches the credential and the content type.
    ///
    /// The idempotency key is set here because the chain runs once per attempt, and a key minted
    /// there would differ on a replay.
    ///
    /// - Parameter path: the route's path, as `/api/v2/MoneyIn/getpaid`.
    /// - Parameter route: the route as a template, the form a log names the request by.
    /// - Parameter query: the query items the route reads, such as `achValidation`.
    /// - Parameter idempotencyKey: the key to carry as the `idempotencyKey` header; nil sends none.
    /// - Parameter body: the request's body, already encoded as the route reads it.
    /// - Returns: the request the transport sends.
    private func buildRequest(
        path: String,
        route: String,
        query: [URLQueryItem],
        idempotencyKey: String?,
        body: Data,
        isCallerRefusal: @escaping @Sendable (PayabliResponse) -> Bool = { _ in false }
    ) throws -> PayabliRequest {
        try PayabliRequest(
            method: .post,
            path: path,
            route: route,
            query: query,
            headers: Self.headers(idempotencyKey: idempotencyKey),
            body: body,
            isCallerRefusal: isCallerRefusal,
            isOpenOutcome: PaymentAnswerCode.isOpenOutcomeAnswered401
        )
    }

    /// Builds a request for a route that carries everything it needs in its path.
    ///
    /// The request carries no body, not an empty object.
    ///
    /// - Parameter path: the route's path, as `/api/v2/MoneyIn/void/<transId>`.
    /// - Parameter route: the route as a template, the form a log names the request by.
    /// - Parameter query: the query items the route reads, empty on these routes.
    /// - Parameter idempotencyKey: the key to carry as the `idempotencyKey` header; nil sends none.
    /// - Returns: the request the transport sends, with no body.
    private func buildRequest(
        path: String,
        route: String,
        query: [URLQueryItem],
        idempotencyKey: String?
    ) throws -> PayabliRequest {
        try PayabliRequest(
            method: .post,
            path: path,
            route: route,
            query: query,
            headers: Self.headers(idempotencyKey: idempotencyKey),
            isCallerRefusal: PaymentAnswerCode.isPayerRefusalAnswered401,
            isOpenOutcome: PaymentAnswerCode.isOpenOutcomeAnswered401
        )
    }

    private static func headers(idempotencyKey: String?) throws -> [String: String] {
        guard let idempotencyKey else { return [:] }
        return [payabliIdempotencyKeyHeader: try sendableKey(idempotencyKey)]
    }

    /// The key as it will be sent, or a refusal.
    ///
    /// A key that is blank once trimmed, or cannot sit in a header, is refused, so a key the caller set
    /// always reaches the header.
    ///
    /// - Parameter key: the key as the caller set it.
    /// - Returns: the trimmed key, as the `idempotencyKey` header carries it.
    /// - Throws: ``PayabliPayInError/InvalidInput`` when the key is blank once trimmed or cannot sit in a header.
    private static func sendableKey(_ key: String) throws -> String {
        let trimmed = key.payabliCaptureTrimmed
        guard !trimmed.isBlank else {
            throw PayabliPayInError.InvalidInput(field: PayInFieldPath.idempotencyKey, reason: "The idempotency key cannot be blank.")
        }
        guard trimmed.isHeaderSafe else {
            throw PayabliPayInError.InvalidInput(
                field: PayInFieldPath.idempotencyKey,
                reason: "The idempotency key may contain printable ASCII only."
            )
        }
        return trimmed
    }

    /// Whether a failure leaves a money-moving request's outcome open, so it may have taken the payment.
    ///
    /// Open: a cancellation, a network failure, a 5xx, an unreadable answer, a `409` and anything unclassified.
    /// A decline, a validation refusal, a rate limit and a refused credential are answers.
    ///
    /// - Parameter failure: the failure a send ended in, classified by its ``PayabliErrorType``.
    /// - Returns: whether the failure leaves the outcome open.
    private static func leavesOutcomeUnknown(_ failure: any Error) -> Bool {
        guard let code = (failure as? any PayabliError)?.type else {
            // Not this SDK's error at all, so nothing classified it and nothing can say it settled.
            return true
        }
        switch code {
        case .networkError, .decodingError, .userCancelled, .serverError, .unknown, .conflict, .retryRefused,
             .tapNotCompleted, .paymentOutcomeUnknown, .paymentNotClosed, .chargeNotFinished:
            return true
        case .paymentDeclined, .rateLimited, .missingToken, .tokenExpired,
             .tokenMalformed, .tokenProviderFailed, .invalidSignature, .permissionDenied,
             .sessionBurned, .invalidConfiguration, .validation,
             .deviceKeyUnavailable, .deviceSetupUnsupported, .sdkInternalError, .sessionNotInitialized,
             .deviceServicesOutdated,
             .devicePendingActivation, .deviceSetupRequired, .deviceSetupRefused, .deviceSetupUnavailable,
             .deviceSetupNotConfigured, .entryPointRefused, .readerCredentialsUnusable, .deviceOSUnsupported,
             .deviceHardwareUnsupported, .termsNotAccepted, .cardPresentNotEnabled, .readerDeviceRefused,
             .readerUnavailable, .readerSessionExpired, .paymentNotOpened, .cardDeclined, .activationCodeMalformed,
             .activationCodeIncorrect, .activationCodeExpired, .activationAttemptsExhausted, .activationCodeNotIssued,
             .deviceNotPending, .terminalNotReady, .tooManyOpenCharges, .deviceIdentityUnavailable,
             .paymentNotTaken, .transactionNotFound, .retryNotSamePayment, .paymentReferenceOpen, .contactlessDisabled,
             .merchantCredentialsRefused:
            return false
        }
    }

    private func perform(
        _ request: PayabliRequest,
        carriesKey: Bool = false
    ) async throws -> PayabliPayInResult {
        var answer: PayabliResponse?
        do {
            let response = try await transport.perform(request)
            answer = response
            return try decodeAnswer(from: response)
        } catch {
            let mapped = error as? StatusFailure
            let failure: any Error = if let mapped {
                mapped.failure
            } else if PayInInterruption.isCancellation(error) {
                CancellationError()
            } else {
                error
            }
            let conflict = mapped?.isConflict ?? false
            let refusesKey = mapped?.refusesKey ?? false
            // A credential that was never obtained arrives as `.tokenExpired` or
            // `.tokenProviderFailed`, both of which `leavesOutcomeUnknown` answers false for: nothing
            // was sent, so the outcome is known and there is no key to report.
            let open = conflict || Self.leavesOutcomeUnknown(failure)
            guard carriesKey, open || refusesKey else { throw failure }
            let interruption = PayabliPayInError.Unsettled(
                type: conflict ? .conflict : PayInInterruption.type(of: failure),
                cause: failure,
                paymentTransId: Self.namedTransaction(in: answer),
                paymentReference: nil
            )
            let onANewKey: any Error = open ? PayInOpenOutcome(interruption: interruption, cause: failure) : failure
            guard refusesKey else { throw onANewKey }
            throw PayInOpenOutcome(interruption: interruption, cause: failure, onANewKey: onANewKey)
        }
    }

    /// The transaction a failed answer names: `data.paymentTransId`, else the v1 body's `responseData.referenceId`,
    /// which a duplicate-payment refusal uses for the earlier payment. Only those fields are decoded, so an answer that
    /// could not otherwise be read still names its transaction.
    ///
    /// - Parameter answer: the answer the failed send got, nil when there was none.
    /// - Returns: the transaction the answer names, trimmed, or nil when it names none.
    private static func namedTransaction(in answer: PayabliResponse?) -> String? {
        guard let answer else { return nil }
        let decoded = try? JSONDecoder().decode(NamedTransaction.self, from: answer.body)
        return decoded?.data?.paymentTransId?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty
            ?? decoded?.responseData?.referenceId?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty
    }

    /// Reads a money route's answer: by its code, then by its status, then by its body.
    ///
    /// - Parameter response: the answer to a money-moving request.
    /// - Returns: the approval a 2xx carries.
    /// - Throws: the failure the code or a 2xx body names, or a ``StatusFailure`` for any other status.
    private func decodeAnswer(from response: PayabliResponse) throws -> PayabliPayInResult {
        let transaction = Self.namedTransaction(in: response)
        switch PaymentAnswerCode(response) {
        case let .payerRefused(code):
            throw PayabliPayInError.Refused(failure: Self.failure(coded: code, answeredBy: response).naming(transaction))
        case let .outcomeOpen(code, _):
            throw PayabliPayInError.ServiceError(failure: Self.failure(coded: code, answeredBy: response).naming(transaction))
        case nil:
            return try decodeByStatus(response, naming: transaction)
        }
    }

    /// Reads an answer no code decided: by its body on a 2xx, by its status otherwise.
    ///
    /// - Parameter response: an answer that names no ``PaymentAnswerCode``.
    /// - Parameter transaction: the transaction the answer names, nil when it names none.
    /// - Returns: the approval a 2xx carries.
    /// - Throws: the failure a 2xx body names, or a ``StatusFailure`` for any other status.
    private func decodeByStatus(_ response: PayabliResponse, naming transaction: String?) throws -> PayabliPayInResult {
        guard response.isSuccessful else {
            throw StatusFailure(
                failure: statusFailure(of: response, naming: transaction),
                isConflict: response.statusCode == 409,
                refusesKey: refusesTheKey(response)
            )
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(PayabliV2Envelope<PayabliPayInTransaction>.self, from: response.body) {
            guard decoded.isApproved else {
                throw Self.unapproved(decoded.failure(httpStatusCode: response.statusCode).naming(transaction))
            }
            return PayabliPayInResult(apiResponse: decoded)
        }
        if let failure = decodeFailure(from: response, decoder: decoder) {
            throw Self.unapproved(failure.naming(transaction))
        }
        throw Self.undecodable(response)
    }

    /// The failure an answer's status maps to, carrying what an unapproved body says about it.
    ///
    /// - Parameter response: an answer that is not a 2xx and whose code decided nothing.
    /// - Parameter transaction: the transaction the answer names, nil when it names none.
    /// - Returns: the failure a caller receives when the request's key was new. It is never an approval.
    private func statusFailure(of response: PayabliResponse, naming transaction: String?) -> any Error {
        // A 400 skips the envelope, which decodes its body too and keeps none of the fields it names.
        if response.statusCode != 400 {
            let decoder = JSONDecoder()
            if let decoded = try? decoder.decode(PayabliV2Envelope<PayabliPayInTransaction>.self, from: response.body) {
                if !decoded.isApproved || response.statusCode == declinedStatus {
                    return Self.unapproved(decoded.failure(httpStatusCode: response.statusCode).naming(transaction))
                }
            } else if let failure = decodeFailure(from: response, decoder: decoder) {
                return Self.unapproved(failure.naming(transaction))
            }
        }

        // A 402 never reaches the mapper's core decline. Its code is read alone, since a field the envelope failed on
        // can sit beside a code that leaves the outcome open.
        if response.statusCode == declinedStatus {
            let failure = PayabliPayInFailure(code: serviceCode(of: response), httpStatusCode: response.statusCode)
            return Self.unapproved(failure.naming(transaction))
        }
        do {
            try mapPayabliHTTPError(response: response)
        } catch {
            return error
        }
        return Self.undecodable(response)
    }

    private static func undecodable(_ response: PayabliResponse) -> PayabliPayInError {
        PayabliPayInError.Undecodable(reason: "Failed to decode payment capture response", httpStatus: response.statusCode)
    }

    /// The failure an unapproved answer is: a decline when it was answered 402, unless its code leaves the outcome
    /// open, or when it classifies as one; otherwise the service's own failure, which therefore never classifies
    /// as a decline.
    ///
    /// - Parameter failure: the answer as the envelope read it.
    /// - Returns: the error a caller receives.
    private static func unapproved(_ failure: PayabliPayInFailure) -> PayabliPayInError {
        let classification = PayabliPayInError.ServiceError.classification(of: failure)
        let open = PayabliPayInError.ServiceError.openOutcome(of: failure) != nil
        return !open && (failure.httpStatusCode == declinedStatus || classification == .paymentDeclined)
            ? PayabliPayInError.Refused(failure: failure)
            : PayabliPayInError.ServiceError(failure: failure)
    }

    /// The failure an answer describes, read from its envelope, else from its code and status alone.
    ///
    /// - Parameter code: the code, as the body named it.
    /// - Parameter response: the answer carrying it.
    /// - Returns: the failure as the envelope reads it, or one carrying only the code and status when it can't be read.
    private static func failure(coded code: String, answeredBy response: PayabliResponse) -> PayabliPayInFailure {
        let envelope = try? JSONDecoder().decode(PayInPaymentFlowFailureEnvelope.self, from: response.body)
        return envelope?.failure(httpStatusCode: response.statusCode)
            ?? PayabliPayInFailure(code: code, httpStatusCode: response.statusCode)
    }

    private func decodeFailure(
        from response: PayabliResponse,
        decoder: JSONDecoder
    ) -> PayabliPayInFailure? {
        guard
            let envelope = try? decoder.decode(PayInPaymentFlowFailureEnvelope.self, from: response.body),
            envelope.isFailure(httpStatusCode: response.statusCode)
        else {
            return nil
        }

        return envelope.failure(httpStatusCode: response.statusCode)
    }
}

private extension PayabliPayInFailure {
    /// This failure, naming the transaction its answer named.
    ///
    /// - Parameter paymentTransId: the transaction the answer named, nil when it named none.
    /// - Returns: a copy carrying it.
    func naming(_ paymentTransId: String?) -> PayabliPayInFailure {
        PayabliPayInFailure(
            code: code,
            reason: reason,
            explanation: explanation,
            action: action,
            status: status,
            detail: detail,
            httpStatusCode: httpStatusCode,
            paymentTransId: paymentTransId
        )
    }
}

/// The status the service answers a declined payment or authorization with.
private let declinedStatus = 402

/// The fields a failed answer names its transaction in, each decoded on its own so a malformed one costs only itself.
private struct NamedTransaction: Decodable {
    struct Payload: Decodable {
        let paymentTransId: String?
    }

    struct OlderPayload: Decodable {
        let referenceId: String?
    }

    let data: Payload?
    let responseData: OlderPayload?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = try? c.decodeIfPresent(Payload.self, forKey: .data)
        responseData = try? c.decodeIfPresent(OlderPayload.self, forKey: .responseData)
    }

    private enum CodingKeys: String, CodingKey {
        case data
        case responseData
    }
}

/// A failure read from an answer's status, because no code in it decided first.
private struct StatusFailure: Error {
    let failure: any Error
    let isConflict: Bool
    let refusesKey: Bool
}

/// A money-moving request whose outcome is open, for the facade to report once it knows which key was sent.
struct PayInOpenOutcome: Error {
    let interruption: PayabliPayInError.Unsettled
    /// What failed, before it was read as an open outcome.
    let cause: any Error
    /// What the request ends in when its key was new, or nil when the answer did not refuse the key.
    var onANewKey: (any Error)?

    /// The answer refused the key, so a resent key stays held.
    var refusedKey: Bool {
        onANewKey != nil
    }
}

private struct TransactionRequestBody: Encodable {
    let accountId: String?
    let customerData: PayabliPayInCustomerData?
    let entryPoint: String
    let ipaddress: String?
    let orderDescription: String?
    let orderId: String?
    let paymentDetails: PayabliPayInPaymentDetails
    let source: String?
    let subdomain: String?
    let subscriptionId: Int64?
}

private struct AuthorizedCaptureBody: Encodable {
    let paymentDetails: PayabliPayInPaymentDetails
}

private struct PayInPaymentFlowFailureEnvelope: Decodable {
    let isSuccess: Bool?
    let code: String?
    let reason: String?
    let explanation: String?
    let action: String?
    let status: Int?
    let title: String?
    let detail: String?
    let message: String?
    let error: String?
    let responseText: String?
    let responseCode: Int?
    let responseData: PayInPaymentFlowFailureResponseData?

    enum CodingKeys: String, CodingKey {
        case isSuccess
        case code
        case reason
        case explanation
        case action
        case status
        case title
        case detail
        case message
        case error
        case responseText
        case responseCode
        case responseData
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isSuccess = try c.decodeIfPresent(Bool.self, forKey: .isSuccess)
        code = c.decodeLossyStringIfPresent(forKey: .code)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation)
        action = try c.decodeIfPresent(String.self, forKey: .action)
        status = c.decodeLossyIntIfPresent(forKey: .status)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        responseText = try c.decodeIfPresent(String.self, forKey: .responseText)
        responseCode = c.decodeLossyIntIfPresent(forKey: .responseCode)
        responseData = try c.decodeIfPresent(PayInPaymentFlowFailureResponseData.self, forKey: .responseData)
    }

    func isFailure(httpStatusCode: Int) -> Bool {
        if isSuccess == false {
            return true
        }
        if let code = code?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty {
            return !PaymentAnswerCode.isApproval(code)
        }
        if !(200 ..< 300).contains(httpStatusCode), preferredMessage != nil {
            return true
        }
        return false
    }

    func failure(httpStatusCode: Int) -> PayabliPayInFailure {
        let failureCode = Self.firstNonEmpty(code, responseCode.map(String.init))
        let failureReason = Self.firstNonEmpty(
            reason,
            responseData?.resultText,
            title,
            responseText,
            message,
            error
        )
        let failureExplanation = Self.firstNonEmpty(
            explanation,
            responseData?.explanation,
            detail,
            responseData?.detail
        )
        let failureAction = Self.firstNonEmpty(action, responseData?.todoAction)
        let failureDetail = Self.firstNonEmpty(detail, responseData?.detail)

        return PayabliPayInFailure(
            code: failureCode,
            reason: failureReason,
            explanation: failureExplanation,
            action: failureAction,
            status: status ?? responseCode,
            detail: failureDetail,
            httpStatusCode: httpStatusCode
        )
    }

    private var preferredMessage: String? {
        Self.firstNonEmpty(
            explanation,
            responseData?.explanation,
            reason,
            responseData?.resultText,
            title,
            detail,
            responseData?.detail,
            responseText,
            message,
            error
        )
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let trimmed = value?.payabliCaptureTrimmed.payabliCaptureNilIfEmpty {
                return trimmed
            }
        }
        return nil
    }
}

private struct PayInPaymentFlowFailureResponseData: Decodable {
    let resultText: String?
    let explanation: String?
    let todoAction: String?
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case resultText
        case explanation
        case todoAction
        case detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resultText = try c.decodeIfPresent(String.self, forKey: .resultText)
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation)
        todoAction = try c.decodeIfPresent(String.self, forKey: .todoAction)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
    }
}

private extension PayabliPayInRequest {
    func queryItems(allowsACHValidation: Bool) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if allowsACHValidation {
            appendBool(options.achValidation, name: "achValidation", to: &items)
        }
        appendBool(options.forceCustomerCreation, name: "forceCustomerCreation", to: &items)
        return items
    }

    func appendBool(_ value: Bool?, name: String, to items: inout [URLQueryItem]) {
        guard let value else { return }
        items.append(URLQueryItem(name: name, value: value ? "true" : "false"))
    }
}

private extension KeyedDecodingContainer {
    func decodeLossyStringIfPresent(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? decodeIfPresent(Int64.self, forKey: key) {
            return String(value)
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    func decodeLossyIntIfPresent(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }
}

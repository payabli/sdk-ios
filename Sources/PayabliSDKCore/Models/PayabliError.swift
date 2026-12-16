import Foundation

/// Platform-aligned error codes.
public enum PayabliErrorType: String, Sendable, CaseIterable {
    case missingToken = "MISSING_TOKEN"
    case tokenExpired = "TOKEN_EXPIRED"
    case tokenMalformed = "TOKEN_MALFORMED"

    /// The host's `tokenProvider` returned no token the SDK could use. ``PayabliError/detail`` names
    /// the specific failure. The SDK does not retry on this code; a subsequent SDK call invokes the
    /// callback again.
    case tokenProviderFailed = "TOKEN_PROVIDER_FAILED"
    case invalidSignature = "INVALID_SIGNATURE"
    case permissionDenied = "PERMISSION_DENIED"
    case sessionBurned = "SESSION_BURNED"

    /// HTTP 402, an issuer decline.
    ///
    /// Telling this apart from ``unknown`` is what lets a retry policy say "never retry a decline"
    /// without matching on prose.
    case paymentDeclined = "PAYMENT_DECLINED"

    /// The service could not process the request: an HTTP 5xx, or an answer whose own response code
    /// reports a problem rather than a refusal.
    ///
    /// A classification and not a licence to repeat: on a money-moving call the request may already have
    /// been executed, so a repeat without the original key can take the payment again. Whether an
    /// operation is safe to repeat is the operation's to say.
    case serverError = "SERVER_ERROR"

    /// HTTP 429, and the one status whose correct handling is unreachable without a code of its own:
    /// folded into ``unknown`` it could never be retried, because an unclassified status must not be.
    ///
    /// Safe to repeat, unlike a server error: the service refused to act rather than failing while
    /// acting, so nothing was executed.
    case rateLimited = "RATE_LIMITED"

    /// HTTP 409. The request conflicts with the state the service holds.
    ///
    /// Says no more than the status does, because the status mapping serves every route. What a
    /// conflict means is the route's to say: on a money-moving one it is a repeat the service refused,
    /// which settles what happens to the key and leaves the payment's outcome open. Reading that
    /// meaning in here would give a conflict on any other route a sense it has not earned.
    case conflict = "CONFLICT"

    // Client-side error codes (not from the API).
    case invalidConfiguration = "INVALID_CONFIGURATION"
    case networkError = "NETWORK_ERROR"
    case decodingError = "DECODING_ERROR"
    case userCancelled = "USER_CANCELLED"
    case validation = "VALIDATION_ERROR"
    case unknown = "UNKNOWN"
    case sdkInternalError = "SDK_INTERNAL_ERROR"
    case sessionNotInitialized = "SESSION_NOT_INITIALIZED"
    /// No transaction is visible under this identifier yet. A transaction can take a short while to appear,
    /// so this is not proof no payment was made. Read again later rather than charging again.
    case transactionNotFound = "TRANSACTION_NOT_FOUND"
    /// A retry was refused because an earlier attempt at the same payment reached the service. That attempt's
    /// outcome is still unknown, so check the payment before trying again.
    case retryRefused = "RETRY_REFUSED"
    /// A retry described a different payment from the one whose outcome is unknown, so nothing was sent.
    case retryNotSamePayment = "RETRY_NOT_SAME_PAYMENT"
    /// Another call for this payment is still under way or its outcome is unknown, so nothing was sent.
    case paymentReferenceOpen = "PAYMENT_REFERENCE_OPEN"

    // Card-present.
    case deviceKeyUnavailable = "DEVICE_KEY_UNAVAILABLE"
    case deviceSetupUnsupported = "DEVICE_SETUP_UNSUPPORTED"
    case deviceServicesOutdated = "DEVICE_SERVICES_OUTDATED"
    case devicePendingActivation = "DEVICE_PENDING_ACTIVATION"
    case deviceSetupRequired = "DEVICE_SETUP_REQUIRED"
    case deviceSetupRefused = "DEVICE_SETUP_REFUSED"
    case deviceSetupUnavailable = "DEVICE_SETUP_UNAVAILABLE"
    case deviceSetupNotConfigured = "DEVICE_SETUP_NOT_CONFIGURED"
    case entryPointRefused = "ENTRY_POINT_REFUSED"
    case readerCredentialsUnusable = "READER_CREDENTIALS_UNUSABLE"
    case deviceOSUnsupported = "DEVICE_OS_UNSUPPORTED"
    case deviceHardwareUnsupported = "DEVICE_HARDWARE_UNSUPPORTED"
    case termsNotAccepted = "TERMS_NOT_ACCEPTED"
    case cardPresentNotEnabled = "CARD_PRESENT_NOT_ENABLED"
    case readerDeviceRefused = "READER_DEVICE_REFUSED"
    case readerUnavailable = "READER_UNAVAILABLE"
    case readerSessionExpired = "READER_SESSION_EXPIRED"
    case tapNotCompleted = "TAP_NOT_COMPLETED"
    case paymentNotOpened = "PAYMENT_NOT_OPENED"
    case cardDeclined = "CARD_DECLINED"
    case paymentOutcomeUnknown = "PAYMENT_OUTCOME_UNKNOWN"
    case paymentNotClosed = "PAYMENT_NOT_CLOSED"
    case activationCodeMalformed = "ACTIVATION_CODE_MALFORMED"
    case activationCodeIncorrect = "ACTIVATION_CODE_INCORRECT"
    case activationCodeExpired = "ACTIVATION_CODE_EXPIRED"
    case activationAttemptsExhausted = "ACTIVATION_ATTEMPTS_EXHAUSTED"
    case activationCodeNotIssued = "ACTIVATION_CODE_NOT_ISSUED"
    case deviceNotPending = "DEVICE_NOT_PENDING"
    case terminalNotReady = "TERMINAL_NOT_READY"
    case tooManyOpenCharges = "TOO_MANY_OPEN_CHARGES"
    case deviceIdentityUnavailable = "DEVICE_IDENTITY_UNAVAILABLE"
    case chargeNotFinished = "CHARGE_NOT_FINISHED"
    case paymentNotTaken = "PAYMENT_NOT_TAKEN"
    /// The device's contactless radio is switched off. Part of the published catalog, and never reported on iOS:
    /// an iPhone has no switch for its contactless radio.
    case contactlessDisabled = "CONTACTLESS_DISABLED"
    /// The payment processor refused this merchant's account, so the card was not charged. Charging again fails the
    /// same way until the merchant's processor setup is fixed.
    case merchantCredentialsRefused = "MERCHANT_CREDENTIALS_REFUSED"
}

extension PayabliErrorType: PayabliLoggable {
    package var logDescription: String {
        rawValue
    }
}

/// A response code read from the service's answer: 1 to 4 ASCII digits, or an ASCII capital and 4 digits. It is
/// held as numbers, and any other text is written `[unexpected]`. Only decoding an answer makes one.
package struct ResponseCode: Sendable, Equatable, Decodable, PayabliLoggable {
    /// The capital's ASCII value, or 0 when the code has none.
    private let letter: Int
    private let digits: Int
    /// How many digits the code has, or 0 when the text had another shape.
    private let width: Int

    /// Reads the code as the service sends it: text, or a number in the legacy envelope.
    ///
    /// - Parameter decoder: the decoder positioned at the code's value.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            self.init(text: String(number))
        } else {
            self.init(text: try container.decode(String.self))
        }
    }

    /// Parses the text byte by byte, so only ASCII digits and capitals are read.
    ///
    /// - Parameter text: the code as the answer carried it.
    private init(text: String) {
        let bytes = Array(text.utf8)
        let isDigit = { (byte: UInt8) in (0x30 ... 0x39).contains(byte) }
        let hasLetter = bytes.count == 5 && (0x41 ... 0x5A).contains(bytes[0])
        let numeral = hasLetter ? Array(bytes.dropFirst()) : bytes
        guard (hasLetter ? numeral.count == 4 : (1 ... 4).contains(numeral.count)), numeral.allSatisfy(isDigit) else {
            letter = 0
            digits = 0
            width = 0
            return
        }
        letter = hasLetter ? Int(bytes[0]) : 0
        digits = numeral.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        width = numeral.count
    }

    package var logDescription: String {
        guard width > 0 else { return "[unexpected]" }
        let number = String(digits)
        let padded = String(repeating: "0", count: width - number.count) + number
        return letter == 0 ? padded : String(UnicodeScalar(UInt8(letter))) + padded
    }
}

/// What a host does about a failure. Each ``PayabliErrorType`` belongs to one.
public enum PayabliErrorCategory: String, Sendable, CaseIterable {
    /// The SDK could not obtain or use a credential, a token or this device's setup. A provider that
    /// failed is asked again on the next call. `tokenExpired` means a fresh token was refused too, so
    /// the session is finished until `PayabliSession.initialize`, once the cause is fixed. It leaves the session usable
    /// when another call had already replaced the refused token, or was replacing it, and when a Tap to Pay
    /// device setup's own request was refused after the renewal, where the next setup call asks again. A
    /// setup call that fails with it at once, without calling the provider, means the session is finished:
    /// call `PayabliSession.initialize`, then create the terminal again from the new session. A device
    /// setup that has ended, which the state reports, is established again by calling `PayabliTTP.initialize()`.
    case credential = "CREDENTIAL"

    /// The same call may work later.
    case retryLater = "RETRY_LATER"

    /// The call may have taken effect; check before repeating it.
    case outcomeUnknown = "OUTCOME_UNKNOWN"

    /// Someone changes the setup.
    case configuration = "CONFIGURATION"

    /// The request has to change.
    case invalidRequest = "INVALID_REQUEST"

    /// Do not repeat it.
    case declined = "DECLINED"

    /// This handset cannot do it.
    case device = "DEVICE"

    /// Report it.
    case `internal` = "INTERNAL"
}

/// The catalog: one number, message and category per code, the same on every platform the SDK ships on.
/// Numbers are allocated by area, core in the 1000s and card-present in the 3000s, and are never reused.
public extension PayabliErrorType {
    /// This code's Objective-C name, whose raw value is the catalog number.
    var code: PayabliErrorTypeCode {
        switch self {
        case .missingToken: .missingToken
        case .tokenExpired: .tokenExpired
        case .tokenMalformed: .tokenMalformed
        case .tokenProviderFailed: .tokenProviderFailed
        case .invalidSignature: .invalidSignature
        case .permissionDenied: .permissionDenied
        case .sessionBurned: .sessionBurned
        case .paymentDeclined: .paymentDeclined
        case .serverError: .serverError
        case .rateLimited: .rateLimited
        case .conflict: .conflict
        case .invalidConfiguration: .invalidConfiguration
        case .networkError: .networkError
        case .decodingError: .decodingError
        case .userCancelled: .userCancelled
        case .validation: .validation
        case .unknown: .unknown
        case .sdkInternalError: .sdkInternalError
        case .sessionNotInitialized: .sessionNotInitialized
        case .transactionNotFound: .transactionNotFound
        case .retryRefused: .retryRefused
        case .retryNotSamePayment: .retryNotSamePayment
        case .paymentReferenceOpen: .paymentReferenceOpen
        case .deviceKeyUnavailable: .deviceKeyUnavailable
        case .deviceSetupUnsupported: .deviceSetupUnsupported
        case .deviceServicesOutdated: .deviceServicesOutdated
        case .devicePendingActivation: .devicePendingActivation
        case .deviceSetupRequired: .deviceSetupRequired
        case .deviceSetupRefused: .deviceSetupRefused
        case .deviceSetupUnavailable: .deviceSetupUnavailable
        case .deviceSetupNotConfigured: .deviceSetupNotConfigured
        case .entryPointRefused: .entryPointRefused
        case .readerCredentialsUnusable: .readerCredentialsUnusable
        case .deviceOSUnsupported: .deviceOSUnsupported
        case .deviceHardwareUnsupported: .deviceHardwareUnsupported
        case .termsNotAccepted: .termsNotAccepted
        case .cardPresentNotEnabled: .cardPresentNotEnabled
        case .readerDeviceRefused: .readerDeviceRefused
        case .readerUnavailable: .readerUnavailable
        case .readerSessionExpired: .readerSessionExpired
        case .tapNotCompleted: .tapNotCompleted
        case .paymentNotOpened: .paymentNotOpened
        case .cardDeclined: .cardDeclined
        case .paymentOutcomeUnknown: .paymentOutcomeUnknown
        case .paymentNotClosed: .paymentNotClosed
        case .activationCodeMalformed: .activationCodeMalformed
        case .activationCodeIncorrect: .activationCodeIncorrect
        case .activationCodeExpired: .activationCodeExpired
        case .activationAttemptsExhausted: .activationAttemptsExhausted
        case .activationCodeNotIssued: .activationCodeNotIssued
        case .deviceNotPending: .deviceNotPending
        case .terminalNotReady: .terminalNotReady
        case .tooManyOpenCharges: .tooManyOpenCharges
        case .deviceIdentityUnavailable: .deviceIdentityUnavailable
        case .chargeNotFinished: .chargeNotFinished
        case .paymentNotTaken: .paymentNotTaken
        case .contactlessDisabled: .contactlessDisabled
        case .merchantCredentialsRefused: .merchantCredentialsRefused
        }
    }

    /// The catalog number, the same on every platform.
    var number: Int {
        code.rawValue
    }

    /// Fixed SDK text. The service's own words stay in ``PayabliError/reason`` and ``PayabliError/detail``.
    var message: String {
        switch self {
        case .missingToken: "No access token is available."
        case .tokenExpired: "The access token expired or was rejected."
        case .tokenMalformed: "The access token could not be read."
        case .tokenProviderFailed: "The token provider did not return a usable token."
        case .invalidSignature: "The request signature was rejected."
        case .permissionDenied: "The credentials are not permitted to make this request."
        case .sessionBurned: "The session can no longer be used."
        case .paymentDeclined: "The payment was declined."
        case .serverError: "The service could not process the request."
        case .rateLimited: "Too many requests. Try again later."
        case .conflict: "The request conflicts with the state the service holds."
        case .invalidConfiguration: "The SDK is not configured correctly."
        case .networkError: "The service could not be reached."
        case .decodingError: "The response could not be read."
        case .userCancelled: "The person cancelled."
        case .validation: "The request was refused as invalid."
        case .unknown: "An unexpected error occurred."
        case .sdkInternalError: "The SDK failed before the request was sent."
        case .sessionNotInitialized: "The session has not been initialized."
        case .transactionNotFound:
            "No transaction is visible under this identifier yet. A transaction can take a short while to appear, "
                + "so this is not proof no payment was made. Read again later rather than charging again."
        case .retryRefused:
            "An earlier attempt at this payment reached the service, so this retry was not sent on. "
                + "Check that payment before trying again."
        case .retryNotSamePayment:
            "This retry describes a different payment from the one still unresolved, so it was not sent. "
                + "Check that payment first; to charge a different payment, send it as a new payment."
        case .paymentReferenceOpen:
            "Another call for this payment is still under way or its outcome is unknown, so this one was not sent. "
                + "Check that payment's outcome first."
        case .deviceKeyUnavailable: "This device's secure storage is unavailable."
        case .deviceSetupUnsupported: "This device cannot be set up for card-present payments."
        case .deviceServicesOutdated: "Google Play on this device must be installed, updated or signed in."
        case .devicePendingActivation: "This device is waiting for its activation code."
        case .deviceSetupRequired: "This device must be set up again."
        case .deviceSetupRefused: "This device was refused during setup."
        case .deviceSetupUnavailable: "Device setup is temporarily unavailable."
        case .deviceSetupNotConfigured: "Device setup is not configured for this app or environment."
        case .entryPointRefused: "The entry point is not available for this request."
        case .readerCredentialsUnusable: "The card reader's configuration is incomplete."
        case .deviceOSUnsupported: "This device's operating system version cannot take contactless payments."
        case .deviceHardwareUnsupported: "This device cannot take contactless payments."
        case .termsNotAccepted: "The merchant has not accepted the Tap to Pay terms."
        case .cardPresentNotEnabled: "Card-present payments are not enabled for this paypoint."
        case .readerDeviceRefused: "This device is not set up for Tap to Pay with this app. Contact Payabli support with the device ID."
        case .readerUnavailable: "The card reader could not be started."
        case .readerSessionExpired: "The card reader session expired."
        case .tapNotCompleted: "The card read did not complete."
        case .paymentNotOpened: "The service did not open the payment."
        case .cardDeclined: "The card was declined."
        case .paymentOutcomeUnknown: "The payment's outcome could not be confirmed."
        case .paymentNotClosed: "The payment could not be closed."
        case .activationCodeMalformed: "The activation code must be six digits."
        case .activationCodeIncorrect: "The activation code is incorrect."
        case .activationCodeExpired: "The activation code has expired."
        case .activationAttemptsExhausted: "Too many incorrect activation codes were entered."
        case .activationCodeNotIssued: "No activation code has been issued for this device."
        case .deviceNotPending: "This device is not waiting for activation."
        case .terminalNotReady: "The terminal is not ready for this call."
        case .tooManyOpenCharges: "Too many charges are waiting to be resolved."
        case .deviceIdentityUnavailable: "This device cannot be identified."
        case .chargeNotFinished:
            "An earlier charge on this device hasn't finished. Check that payment before charging again, or wait four minutes."
        case .paymentNotTaken: "The payment was not taken, and the card was not charged. Try again."
        case .contactlessDisabled: "Contactless (NFC) is turned off on this device. Turn it on in Settings."
        case .merchantCredentialsRefused:
            "The processor refused this merchant's account. Contact Payabli support to check the merchant's processor setup."
        }
    }

    var category: PayabliErrorCategory {
        switch self {
        case .missingToken, .tokenExpired, .tokenMalformed, .tokenProviderFailed, .invalidSignature, .sessionBurned,
             .deviceSetupRequired:
            .credential
        case .permissionDenied, .invalidConfiguration, .deviceServicesOutdated, .devicePendingActivation,
             .deviceSetupNotConfigured, .entryPointRefused, .readerCredentialsUnusable, .termsNotAccepted,
             .cardPresentNotEnabled, .activationCodeExpired, .activationAttemptsExhausted, .activationCodeNotIssued,
             .contactlessDisabled, .merchantCredentialsRefused:
            .configuration
        case .paymentDeclined, .paymentNotOpened, .cardDeclined:
            .declined
        case .serverError, .networkError, .decodingError, .userCancelled, .unknown, .conflict, .retryRefused,
             .tapNotCompleted, .paymentOutcomeUnknown, .paymentNotClosed, .chargeNotFinished:
            .outcomeUnknown
        case .rateLimited, .deviceKeyUnavailable, .deviceSetupUnavailable, .readerUnavailable, .readerSessionExpired,
             .transactionNotFound, .paymentNotTaken:
            .retryLater
        case .validation, .sessionNotInitialized, .activationCodeMalformed, .activationCodeIncorrect, .deviceNotPending, .terminalNotReady,
             .tooManyOpenCharges, .retryNotSamePayment, .paymentReferenceOpen:
            .invalidRequest
        case .deviceSetupUnsupported, .deviceSetupRefused, .deviceOSUnsupported, .deviceHardwareUnsupported,
             .readerDeviceRefused, .deviceIdentityUnavailable:
            .device
        case .sdkInternalError:
            .internal
        }
    }
}

/// Root error type for PayabliSDK.
///
/// All SDK-originated errors conform to `PayabliError`. Components may extend
/// this with domain-specific error types (e.g. `TapToPayError`).
public protocol PayabliError: LocalizedError, Sendable {
    /// The catalog entry. A host switches on it.
    var type: PayabliErrorType { get }

    /// Human-readable short description.
    var reason: String { get }

    /// Optional detailed explanation.
    var detail: String? { get }

    /// The status line of the response this failure was read from, never a body's own `status` field.
    ///
    /// `nil` when no response was read: the request never reached the service, its answer was lost, or the
    /// SDK refused the call before sending it.
    var httpStatus: Int? { get }

    /// The service's own code for this failure, for example `E1001`.
    ///
    /// `nil` when no response was read, when the response named no code, or when its body could not be read.
    var rawCode: String? { get }
}

public extension PayabliError {
    /// `nil`, for a failure that was not read from a response.
    var httpStatus: Int? {
        nil
    }

    /// `nil`, for a failure that was not read from a response.
    var rawCode: String? {
        nil
    }

    /// The catalog number.
    var code: Int {
        type.number
    }

    /// What a host does about the failure.
    var category: PayabliErrorCategory {
        type.category
    }

    /// Fixed SDK text, the same on every platform.
    var message: String {
        type.message
    }

    /// What `localizedDescription` returns: the reason, then the detail when it adds to it. This is the
    /// service's text and can repeat what was submitted, so don't show it to a payer or an operator, or log it.
    /// Show a message for `category`, and log `code`.
    var errorDescription: String? {
        guard let detail, !detail.isEmpty, detail != reason else { return reason }
        return "\(reason): \(detail)"
    }
}

/// A generic transport or client-side error.
public struct PayabliGenericError: PayabliError {
    public let type: PayabliErrorType
    public let reason: String
    public let detail: String?
    public let underlying: Error?
    public let httpStatus: Int?
    public let rawCode: String?
    /// The token-provider call this SDK raised the error into, which a copy built with the public initializer does not
    /// carry.
    package let raisedInto: UUID?

    /// A failure no response was read for, so it carries no status and no code.
    ///
    /// - Parameter type: the catalog entry.
    /// - Parameter reason: short human-readable summary.
    /// - Parameter detail: longer explanation, when there is one.
    /// - Parameter underlying: the failure this one reports, when there is one.
    public init(
        type: PayabliErrorType,
        reason: String,
        detail: String? = nil,
        underlying: Error? = nil
    ) {
        self.init(type: type, reason: reason, detail: detail, underlying: underlying, httpStatus: nil, rawCode: nil)
    }

    /// A failure read from a response.
    ///
    /// - Parameter type: the catalog entry.
    /// - Parameter reason: short human-readable summary.
    /// - Parameter detail: longer explanation, when there is one.
    /// - Parameter underlying: the failure this one reports, when there is one.
    /// - Parameter httpStatus: the response's status line.
    /// - Parameter rawCode: the code the response's body named, when it named one.
    package init(
        type: PayabliErrorType,
        reason: String,
        detail: String? = nil,
        underlying: Error? = nil,
        httpStatus: Int?,
        rawCode: String?
    ) {
        self.type = type
        self.reason = reason
        self.detail = detail
        self.underlying = underlying
        self.httpStatus = httpStatus
        self.rawCode = rawCode
        raisedInto = nil
    }

    /// The refusal of a token read made from inside the provider call `mintID`.
    ///
    /// - Parameter type: the catalog entry.
    /// - Parameter reason: short human-readable summary.
    /// - Parameter detail: longer explanation.
    /// - Parameter mintID: the provider call the refusal is raised into.
    package init(type: PayabliErrorType, reason: String, detail: String, raisedInto mintID: UUID) {
        self.type = type
        self.reason = reason
        self.detail = detail
        underlying = nil
        httpStatus = nil
        rawCode = nil
        raisedInto = mintID
    }
}

// MARK: - RFC 7807 validation / server errors

/// Field-level validation error entry in an RFC 7807 response.
public struct PayabliFieldError: Decodable, Sendable {
    public let message: String
    public let suggestion: String?

    /// - Parameter message: what is wrong with the field.
    /// - Parameter suggestion: how to correct it, when there is a way to say so.
    public init(message: String, suggestion: String? = nil) {
        self.message = message
        self.suggestion = suggestion
    }

    /// Reads both shapes the platform sends: a bare string becomes `message` with
    /// no suggestion, and the declared object decodes as-is. Both are live.
    ///
    /// - Parameter decoder: the container the field entry arrives in, a bare string or the declared object.
    public init(from decoder: any Decoder) throws {
        if let message = try? decoder.singleValueContainer().decode(String.self) {
            self.message = message
            suggestion = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(String.self, forKey: .message)
        suggestion = try container.decodeIfPresent(String.self, forKey: .suggestion)
    }

    enum CodingKeys: String, CodingKey {
        case message, suggestion
    }
}

/// HTTP 400 validation error (RFC 7807).
public struct PayabliValidationError: PayabliError, Decodable {
    static let defaultReason = "Validation failed"

    public let reason: String
    public let detail: String?
    public let rawCode: String?

    /// The rejected fields, keyed by name. Empty when the service named none, or named them in a shape that
    /// could not be read.
    public let errors: [String: [PayabliFieldError]]

    public let httpStatus: Int?

    public var type: PayabliErrorType {
        .validation
    }

    /// Appends each rejected field and the message the server sent for it, which
    /// is the part that says what to correct. The reason alone is usually
    /// "Validation failed", which names no field.
    ///
    /// `suggestion` is left out: it can quote a corrected value, and a value is
    /// what this must not carry.
    ///
    /// Like every error's description, this is the service's text and can repeat what was submitted, so it is
    /// neither shown to a payer nor logged.
    public var errorDescription: String? {
        var parts = [reason]
        if let detail, !detail.isEmpty, detail != reason {
            parts.append(detail)
        }
        for (field, entries) in errors.sorted(by: { $0.key < $1.key }) {
            for entry in entries {
                parts.append("\(field): \(entry.message)")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Builds the error the service answers a refused request with, for a host's own tests.
    ///
    /// - Parameter httpStatus: the status the response carried.
    /// - Parameter reason: the refusal's summary.
    /// - Parameter detail: the service's explanation, if any.
    /// - Parameter rawCode: the code the response's body named, if any.
    /// - Parameter errors: the rejected fields, keyed by name.
    public init(
        httpStatus: Int,
        reason: String = "Validation failed",
        detail: String? = nil,
        rawCode: String? = nil,
        errors: [String: [PayabliFieldError]] = [:]
    ) {
        self.init(httpStatus: Optional(httpStatus), reason: reason, detail: detail, rawCode: rawCode, errors: errors)
    }

    private init(
        httpStatus: Int?,
        reason: String,
        detail: String?,
        rawCode: String?,
        errors: [String: [PayabliFieldError]]
    ) {
        self.httpStatus = httpStatus
        self.reason = reason
        self.detail = detail
        self.rawCode = rawCode
        self.errors = errors
    }

    /// `errors` decodes separately because the synthesised decoder throws on a
    /// present-but-mismatched value, taking `title` and `detail` with it.
    /// One unreadable entry drops the whole map.
    ///
    /// - Parameter decoder: the validation body's container, whose `errors` map decodes alone so one unreadable entry drops only the map.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reason = try container.decodeIfPresent(String.self, forKey: .title) ?? Self.defaultReason
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        rawCode = (try? container.decodeIfPresent(String.self, forKey: .rawCode)) ?? nil
        errors = ((try? container.decodeIfPresent([String: [PayabliFieldError]].self, forKey: .errors)) ?? nil) ?? [:]
        httpStatus = nil
    }

    /// The same error, carrying the response's status and the code its body named.
    ///
    /// - Parameter httpStatus: the status the response itself carried.
    /// - Parameter rawCode: the code the response's body named, or nil when it named none or could not be read.
    /// - Returns: the same error with `httpStatus` and `rawCode` set.
    package func carrying(httpStatus: Int?, rawCode: String?) -> PayabliValidationError {
        PayabliValidationError(httpStatus: httpStatus, reason: reason, detail: detail, rawCode: rawCode, errors: errors)
    }

    enum CodingKeys: String, CodingKey {
        case title, detail, errors
        case rawCode = "code"
    }
}

/// HTTP 500 server error.
public struct PayabliServerError: PayabliError, Decodable, PayabliRetryAfter {
    static let defaultReason = "Internal server error"

    public let reason: String
    public let detail: String?
    public let httpStatus: Int?
    public let rawCode: String?
    public let retryAfter: TimeInterval?

    public var type: PayabliErrorType {
        .serverError
    }

    /// The empty error, for a 5xx whose body will not decode at all.
    ///
    /// - Parameter httpStatus: the status the response itself carried.
    /// - Parameter retryAfter: the delay the response's `Retry-After` header named, if any.
    init(httpStatus: Int? = nil, retryAfter: TimeInterval? = nil) {
        self.init(reason: Self.defaultReason, detail: nil, httpStatus: httpStatus, rawCode: nil, retryAfter: retryAfter)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reason = try container.decodeIfPresent(String.self, forKey: .title) ?? Self.defaultReason
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        httpStatus = nil
        rawCode = (try? container.decodeIfPresent(String.self, forKey: .rawCode)) ?? nil
        retryAfter = nil
    }

    private init(
        reason: String,
        detail: String?,
        httpStatus: Int?,
        rawCode: String?,
        retryAfter: TimeInterval?
    ) {
        self.reason = reason
        self.detail = detail
        self.httpStatus = httpStatus
        self.rawCode = rawCode
        self.retryAfter = retryAfter
    }

    /// The same error, carrying what only the response envelope knows and the code its body named.
    ///
    /// - Parameter httpStatus: the status the response itself carried.
    /// - Parameter rawCode: the code the response's body named, or nil when it named none or could not be read.
    /// - Parameter retryAfter: the delay the response's `Retry-After` header named, if any.
    /// - Returns: the same error with `httpStatus`, `rawCode` and `retryAfter` set.
    package func carrying(httpStatus: Int, rawCode: String?, retryAfter: TimeInterval?) -> PayabliServerError {
        PayabliServerError(
            reason: reason,
            detail: detail,
            httpStatus: httpStatus,
            rawCode: rawCode,
            retryAfter: retryAfter
        )
    }

    enum CodingKeys: String, CodingKey {
        case title, detail
        case rawCode = "code"
    }
}

/// HTTP 402 declined payment.
public struct PayabliDeclineError: PayabliError, Decodable {
    /// The processor decline code, for example `D0329`. `nil` when the body carried none.
    public let rawCode: String?
    public let reason: String
    public let explanation: String?
    public let action: String?

    public let httpStatus: Int?

    /// The code as a record may show it. Set only from the service's answer, never by decoding a host's text.
    package let loggedCode: ResponseCode?

    static let defaultReason = "Payment declined (402)"

    public var type: PayabliErrorType {
        .paymentDeclined
    }

    public var detail: String? {
        explanation
    }

    /// A decline carries the one thing the payer can act on, so `action` is
    /// worth more here than anywhere else and the default drops it.
    public var errorDescription: String? {
        var parts = [reason]
        if let explanation, !explanation.isEmpty, explanation != reason {
            parts.append(explanation)
        }
        if let action, !action.isEmpty {
            parts.append(action)
        }
        return parts.joined(separator: " · ")
    }

    /// A missing `code` or `reason` degrades that field and does not fail the decode.
    ///
    /// - Parameter decoder: the declined-payment body, whose missing `code` or `reason` degrades that field alone.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rawCode = (try? container.decodeIfPresent(String.self, forKey: .rawCode)) ?? nil
        reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? Self.defaultReason
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation)
        action = try container.decodeIfPresent(String.self, forKey: .action)
        httpStatus = nil
        loggedCode = nil
    }

    /// The empty decline, for a 402 whose body will not decode at all.
    init() {
        rawCode = nil
        reason = Self.defaultReason
        explanation = nil
        action = nil
        httpStatus = nil
        loggedCode = nil
    }

    private init(copying source: PayabliDeclineError, httpStatus: Int?, rawCode: String?, loggedCode: ResponseCode?) {
        self.rawCode = rawCode
        reason = source.reason
        explanation = source.explanation
        action = source.action
        self.httpStatus = httpStatus
        self.loggedCode = loggedCode
    }

    /// The same decline, carrying the response's status and the code its body named.
    ///
    /// - Parameter httpStatus: the status the response itself carried.
    /// - Parameter rawCode: the code the response's body named, or nil when it named none or could not be read.
    /// - Parameter loggedCode: the same code as read from the answer for a record, or nil.
    /// - Returns: the same decline with `httpStatus`, `rawCode` and `loggedCode` set.
    package func carrying(httpStatus: Int?, rawCode: String?, loggedCode: ResponseCode?) -> PayabliDeclineError {
        PayabliDeclineError(copying: self, httpStatus: httpStatus, rawCode: rawCode, loggedCode: loggedCode)
    }

    enum CodingKeys: String, CodingKey {
        case reason, explanation, action
        case rawCode = "code"
    }
}

/// Umbrella error for payment-processing flows. Host apps switch on this to
/// distinguish decline, validation, server, or generic errors.
///
/// A `PayabliError` as well, delegating to whichever error it holds, because this
/// is the type `mapPayabliHTTPError` throws: without the conformance every
/// `error as? any PayabliError` in the SDK, in a host app and in this SDK's own
/// documentation misses the failures it was written for, and falls back to
/// `String(describing:)`, which renders each stored property of the wrapped error.
public enum PayabliPaymentError: PayabliError, PayabliRetryAfter, Sendable {
    case decline(PayabliDeclineError)
    case validation(PayabliValidationError)
    case server(PayabliServerError)
    case generic(PayabliGenericError)

    public var asPayabliError: any PayabliError {
        switch self {
        case let .decline(err): return err
        case let .validation(err): return err
        case let .server(err): return err
        case let .generic(err): return err
        }
    }

    public var type: PayabliErrorType {
        asPayabliError.type
    }

    public var reason: String {
        asPayabliError.reason
    }

    public var detail: String? {
        asPayabliError.detail
    }

    public var httpStatus: Int? {
        asPayabliError.httpStatus
    }

    public var rawCode: String? {
        asPayabliError.rawCode
    }

    /// Defers to the wrapped error for the same reason `code` does: a `catch` or a cast written against
    /// `PayabliRetryAfter` would otherwise miss every 5xx, which is the only case that carries one.
    public var retryAfter: TimeInterval? {
        (asPayabliError as? any PayabliRetryAfter)?.retryAfter
    }

    /// Defers to the wrapped error. An enum that only conforms to `Error`
    /// renders as its case index, so this surfaced as
    /// "PayabliPaymentError error 1" with the parsed reason discarded.
    public var errorDescription: String? {
        asPayabliError.errorDescription
    }
}

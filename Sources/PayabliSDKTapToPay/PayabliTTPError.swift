import Foundation
import PayabliSDKCore

/// The SDK's own card-present failures. A host never receives one: every public call hands its failure
/// over as ``TapToPayError``, through ``TapToPayErrorTranslation``.
package enum PayabliTTPError: Error, Sendable {
    case notInitialized
    case invalidState(current: PayabliTTPSessionState, attempted: String)
    case notReady(current: PayabliTTPSessionState)
    /// `httpStatus` is the refusing answer's when a configuration fetch was refused for it.
    case devicePendingActivation(httpStatus: Int? = nil)
    case attestationRevoked(reason: String, httpStatus: Int? = nil)
    case attestationFailed(reason: String, httpStatus: Int? = nil)
    /// The service holds no attestation for this device, so it has to be set up again before it answers.
    case deviceSetupRequired(reason: String, httpStatus: Int? = nil)
    /// The service refused the attestation this device presented, in its own words.
    case deviceSetupRefused(reason: String, httpStatus: Int? = nil)
    /// The entry point refuses this request at the door, before anything about the device is weighed.
    case entryPointRefused(reason: String, httpStatus: Int? = nil)
    case configFailed(reason: String, httpStatus: Int? = nil)
    /// Card-present payments are not enabled for this paypoint. Carries no reason: the status alone says it.
    case cardPresentNotEnabled(httpStatus: Int? = nil, rawCode: String? = nil)
    case readerSetupFailed(reason: String, paymentTransId: String? = nil)
    /// A gateway credential the reader needs is blank. Carries no field name.
    case readerCredentialsUnusable
    case nfcFailed(reason: String, paymentTransId: String? = nil)
    /// The service refused to open the payment, in its own words, before any card was asked for. `httpStatus` and
    /// `rawCode` are the refusing answer's status and the code its envelope named.
    case paymentNotOpened(reason: String, httpStatus: Int? = nil, rawCode: String? = nil)
    /// The opening was answered with a code that leaves the payment's outcome open, so the processor may have taken
    /// it. `type` is the code's classification, and `paymentTransId` the payment the answer named, when it named one.
    case openingOutcomeUnknown(type: PayabliErrorType, paymentTransId: String?, httpStatus: Int, rawCode: String)
    /// The close was not confirmed. `httpStatus` and `rawCode` are the answer's, when the close was answered.
    case updateFailed(
        reason: String,
        paymentTransId: String,
        capture: PayabliTTPCapture,
        retryAfter: TimeInterval? = nil,
        httpStatus: Int? = nil,
        rawCode: String? = nil
    )
    case tokenExpired
    case activationFailed(reason: String)
    /// The activation code is not the six digits the service reads. Carries no reason.
    case activationCodeMalformed
    case networkError(reason: String)
    /// The merchant has not accepted the terms their platform requires before it
    /// will take a contactless payment. The SDK does not accept on their behalf.
    case termsNotAccepted

    /// This OS build cannot take contactless payments, and nothing the app or
    /// the merchant does reaches that. The remedy is a different device or an
    /// OS upgrade, where every other reader failure is transient or environmental.
    case readerOSVersionNotSupported(paymentTransId: String? = nil, capture: PayabliTTPCapture = .notCharged)

    /// This device's hardware cannot take contactless payments, and nothing the app or the merchant does
    /// reaches that. Carries no reason.
    case readerHardwareUnsupported

    /// The card reader could not be started or kept, in its own words, for a cause that ends only this
    /// attempt or this read. `refusal` is the vendor's, where it named one.
    case readerUnavailable(
        reason: String,
        paymentTransId: String? = nil,
        capture: PayabliTTPCapture = .notCharged,
        refusal: ReaderRefusal? = nil
    )

    /// A precondition the SDK itself checks before it touches the service or the reader failed, in its
    /// own words.
    case guardFailed(reason: String, paymentTransId: String? = nil)

    /// The processor refused the device during a read, so the reader session dies with it and the device
    /// has to be armed again before it reads another card. `refusal` is the vendor's, where it named one.
    case readerDeviceRefused(
        reason: String,
        paymentTransId: String? = nil,
        capture: PayabliTTPCapture = .notCharged,
        refusal: ReaderRefusal? = nil
    )

    /// The reader session is gone, so the session has to be set up again before it reads another card. Not charged
    /// where the reader was missing before the read began; unknown where the session ended during the read.
    case readerSessionExpired(paymentTransId: String? = nil, capture: PayabliTTPCapture)

    /// The processor refused the card. No money moved. `processorState` is the state the processor answered with.
    case cardDeclined(paymentTransId: String, processorState: String? = nil)

    /// The processor answered neither an approval nor a refusal, so the SDK cannot say whether money moved.
    /// `processorState` is the state the processor answered with.
    case outcomeUnknown(paymentTransId: String, processorState: String? = nil)

    /// The processor has no record of the payment, so the card was not charged. Only the close of
    /// a failed read raises it, and only for a key this run minted. `httpStatus`, `rawCode` and `detail` are that
    /// close's answer's.
    case paymentNotTaken(paymentTransId: String, httpStatus: Int? = nil, rawCode: String? = nil, detail: String? = nil)

    /// The processor refused the merchant's account, so the card was not charged. Raised where
    /// ``paymentNotTaken`` is, by a close refused for the merchant. `httpStatus`, `rawCode` and `detail` are that
    /// close's answer's.
    case merchantCredentialsRefused(
        paymentTransId: String,
        httpStatus: Int? = nil,
        rawCode: String? = nil,
        detail: String? = nil
    )
}

package extension PayabliTTPError {
    /// Whether this failure took money from the card.
    var capture: PayabliTTPCapture {
        switch self {
        case .nfcFailed, .outcomeUnknown:
            // Raised once the reader was asked for a card, and the processor may take the sale before it answers.
            return .unknown
        case .openingOutcomeUnknown:
            return .unknown
        case let .updateFailed(_, _, capture, _, _, _),
             let .readerOSVersionNotSupported(_, capture),
             let .readerUnavailable(_, _, capture, _),
             let .readerDeviceRefused(_, _, capture, _),
             let .readerSessionExpired(_, capture):
            return capture
        case .notInitialized, .invalidState, .notReady, .devicePendingActivation, .attestationRevoked,
             .attestationFailed, .deviceSetupRequired, .deviceSetupRefused, .entryPointRefused, .configFailed,
             .cardPresentNotEnabled, .readerSetupFailed, .readerCredentialsUnusable, .readerHardwareUnsupported,
             .guardFailed, .paymentNotOpened, .tokenExpired, .activationFailed, .activationCodeMalformed,
             .networkError, .termsNotAccepted, .cardDeclined, .paymentNotTaken, .merchantCredentialsRefused:
            return .notCharged
        }
    }

    /// The payment this failure belongs to, or `nil` when the SDK holds no identifier for one.
    var paymentTransId: String? {
        switch self {
        case let .nfcFailed(_, paymentTransId),
             let .readerSetupFailed(_, paymentTransId),
             let .readerOSVersionNotSupported(paymentTransId, _),
             let .readerUnavailable(_, paymentTransId, _, _),
             let .readerDeviceRefused(_, paymentTransId, _, _),
             let .readerSessionExpired(paymentTransId, _),
             let .guardFailed(_, paymentTransId),
             let .openingOutcomeUnknown(_, paymentTransId, _, _):
            return paymentTransId
        case let .updateFailed(_, paymentTransId, _, _, _, _),
             let .cardDeclined(paymentTransId, _),
             let .outcomeUnknown(paymentTransId, _),
             let .paymentNotTaken(paymentTransId, _, _, _),
             let .merchantCredentialsRefused(paymentTransId, _, _, _):
            return paymentTransId
        case .notInitialized, .invalidState, .notReady, .devicePendingActivation, .attestationRevoked,
             .attestationFailed, .deviceSetupRequired, .deviceSetupRefused, .entryPointRefused, .configFailed,
             .cardPresentNotEnabled, .readerCredentialsUnusable, .readerHardwareUnsupported, .paymentNotOpened,
             .tokenExpired, .activationFailed, .activationCodeMalformed, .networkError, .termsNotAccepted:
            return nil
        }
    }
}

package extension PayabliTTPError {
    var readerRefusal: ReaderRefusal? {
        switch self {
        case let .readerUnavailable(_, _, _, refusal), let .readerDeviceRefused(_, _, _, refusal):
            refusal
        default:
            nil
        }
    }

    /// The state the processor answered a read with, where that answer is why the charge did not succeed.
    var processorState: String? {
        switch self {
        case let .cardDeclined(_, state), let .outcomeUnknown(_, state):
            state
        default:
            nil
        }
    }

    /// The status and code of the answer this failure was read from, or nil for both when it was read from none.
    var answer: (httpStatus: Int?, rawCode: String?) {
        switch self {
        case let .attestationRevoked(_, httpStatus),
             let .attestationFailed(_, httpStatus),
             let .deviceSetupRequired(_, httpStatus),
             let .deviceSetupRefused(_, httpStatus),
             let .entryPointRefused(_, httpStatus),
             let .configFailed(_, httpStatus),
             let .devicePendingActivation(httpStatus):
            return (httpStatus, nil)
        case let .cardPresentNotEnabled(httpStatus, rawCode),
             let .paymentNotOpened(_, httpStatus, rawCode),
             let .updateFailed(_, _, _, _, httpStatus, rawCode),
             let .paymentNotTaken(_, httpStatus, rawCode, _),
             let .merchantCredentialsRefused(_, httpStatus, rawCode, _):
            return (httpStatus, rawCode)
        case let .openingOutcomeUnknown(_, _, httpStatus, rawCode):
            return (httpStatus, rawCode)
        case .notInitialized, .invalidState, .notReady, .readerSetupFailed,
             .readerCredentialsUnusable, .nfcFailed, .tokenExpired, .activationFailed, .activationCodeMalformed,
             .networkError, .termsNotAccepted, .readerOSVersionNotSupported, .readerHardwareUnsupported,
             .readerUnavailable, .guardFailed, .readerDeviceRefused, .readerSessionExpired, .cardDeclined,
             .outcomeUnknown:
            return (nil, nil)
        }
    }

    /// The same refusal, carrying the status of the answer it was read from, and no code.
    ///
    /// - Parameter httpStatus: the status the refusing answer came with.
    /// - Returns: the refusal with `httpStatus` set, or this failure unchanged when it is not a refusal read from an answer.
    func carrying(httpStatus: Int) -> PayabliTTPError {
        switch self {
        case let .attestationRevoked(reason, _): .attestationRevoked(reason: reason, httpStatus: httpStatus)
        case let .attestationFailed(reason, _): .attestationFailed(reason: reason, httpStatus: httpStatus)
        case let .deviceSetupRequired(reason, _): .deviceSetupRequired(reason: reason, httpStatus: httpStatus)
        case let .deviceSetupRefused(reason, _): .deviceSetupRefused(reason: reason, httpStatus: httpStatus)
        case let .entryPointRefused(reason, _): .entryPointRefused(reason: reason, httpStatus: httpStatus)
        case let .configFailed(reason, _): .configFailed(reason: reason, httpStatus: httpStatus)
        case .devicePendingActivation: .devicePendingActivation(httpStatus: httpStatus)
        default: self
        }
    }
}

// MARK: - PayabliTTPError description

extension PayabliTTPError: LocalizedError {
    private var localizedReason: String {
        switch self {
        case .notInitialized:
            return "PayabliTTP has not been initialized"
        case let .invalidState(current, attempted):
            return "Invalid state \(current) for \(attempted)"
        case let .notReady(current):
            return "Reader not ready (state: \(current))"
        case .devicePendingActivation:
            return "Device is pending activation"
        case .tokenExpired:
            return "Access token expired"
        case .termsNotAccepted:
            return "Contactless payment terms have not been accepted"
        case .readerCredentialsUnusable:
            return "The card reader's configuration is incomplete"
        case .readerOSVersionNotSupported:
            return "This OS version does not support contactless payments"
        case .cardDeclined:
            return "The card was refused"
        case .outcomeUnknown, .openingOutcomeUnknown:
            return "The payment outcome is not known"
        case .paymentNotTaken:
            return "The processor has no record of the payment, so the card was not charged"
        case .merchantCredentialsRefused:
            return "The processor refused this merchant's account, so the card was not charged"
        case .readerHardwareUnsupported:
            return "This device cannot take contactless payments"
        case .readerSessionExpired:
            return "The card reader session expired"
        case .cardPresentNotEnabled:
            return "Card-present payments are not enabled for this paypoint"
        case .activationCodeMalformed:
            return "The activation code must be six digits"
        case let .nfcFailed(reason, _),
             let .readerSetupFailed(reason, _),
             let .readerUnavailable(reason, _, _, _),
             let .readerDeviceRefused(reason, _, _, _),
             let .guardFailed(reason, _),
             let .updateFailed(reason, _, _, _, _, _):
            return reason
        case let .attestationRevoked(reason, _),
             let .attestationFailed(reason, _),
             let .deviceSetupRequired(reason, _),
             let .deviceSetupRefused(reason, _),
             let .entryPointRefused(reason, _),
             let .configFailed(reason, _),
             let .paymentNotOpened(reason, _, _),
             let .activationFailed(reason),
             let .networkError(reason):
            return reason
        }
    }

    package var errorDescription: String? {
        localizedReason
    }
}

extension PayabliTTPError {
    /// Prefix inside a case's reason that marks a person dismissing the sheet. An adapter writes it and the
    /// public edge reads it to report `USER_CANCELLED`.
    static let cancellationReasonPrefix = "cancelled:"
}

extension Error {
    /// Bridges a public call's failure to the `NSError` its `@objc` companion completes with: a
    /// ``TapToPayError`` carries its catalog number as the code in the `"com.payabli.ttp"` domain, and
    /// a cancellation bridges as Swift does.
    ///
    /// - Returns: the bridged `NSError`: a ``TapToPayError`` carries its catalog number as the code, anything else bridges as Swift does.
    func toPayabliNSError() -> NSError {
        if let tapToPayError = self as? TapToPayError {
            return tapToPayError as NSError
        }
        return payabliNSError(domain: TapToPayError.errorDomain)
    }
}

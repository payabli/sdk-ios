import PayabliSDKCore

// The vocabularies Tap to Pay logs. Each is a closed set the SDK declares, so every value may be written.

extension DeviceRoute: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .challenge: "challenge"
        case .register: "register"
        case .attest: "attest"
        case .activate: "activate"
        case .config: "config"
        }
    }
}

extension PayabliTTPSessionState: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .idle: "idle"
        case .attestingDevice: "attesting_device"
        case .fetchingConfig: "fetching_config"
        case .initializingReader: "initializing_reader"
        case .ready: "ready"
        case .charging: "charging"
        case .sessionExpired: "session_expired"
        case .reinitializing: "reinitializing"
        case .pendingActivation: "pending_activation"
        case .pendingTerms: "pending_terms"
        case .failed: "failed"
        }
    }
}

extension ReaderCredentialKey: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .secretKey: "secretKey"
        case .apiKey: "apiKey"
        case .merchantId: "merchantId"
        case .terminalId: "terminalId"
        case .environment: "environment"
        case .currencyCode: "currencyCode"
        case .appleTtpMerchantId: "appleTtpMerchantId"
        case .merchantName: "merchantName"
        case .merchantCategoryCode: "merchantCategoryCode"
        case .terminalProfileId: "terminalProfileId"
        }
    }
}

/// A customer field the charge summary names, by the name it is logged under. The summary says whether each is set,
/// never what it holds.
enum LoggedCustomerField: Sendable, PayabliLoggable {
    case firstName
    case lastName
    case customerNumber
    case customerId
    case company
    case email
    case phone
    case billingAddress1
    case billingAddress2
    case billingCity
    case billingState
    case billingZip
    case billingCountry
    case billingEmail
    case billingPhone
    case shippingAddress1
    case shippingAddress2
    case shippingCity
    case shippingState
    case shippingZip
    case shippingCountry

    var logDescription: String {
        switch self {
        case .firstName: "firstName"
        case .lastName: "lastName"
        case .customerNumber: "customerNumber"
        case .customerId: "customerId"
        case .company: "company"
        case .email: "email"
        case .phone: "phone"
        case .billingAddress1: "billing.address1"
        case .billingAddress2: "billing.address2"
        case .billingCity: "billing.city"
        case .billingState: "billing.state"
        case .billingZip: "billing.zip"
        case .billingCountry: "billing.country"
        case .billingEmail: "billing.email"
        case .billingPhone: "billing.phone"
        case .shippingAddress1: "shipping.address1"
        case .shippingAddress2: "shipping.address2"
        case .shippingCity: "shipping.city"
        case .shippingState: "shipping.state"
        case .shippingZip: "shipping.zip"
        case .shippingCountry: "shipping.country"
        }
    }
}

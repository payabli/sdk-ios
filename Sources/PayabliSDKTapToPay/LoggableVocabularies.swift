import PayabliSDKCore

// The vocabularies Tap to Pay logs. Each is a closed set the SDK declares, so every value may be written.

extension DeviceRoute: PayabliLoggable {}

extension PayabliTTPSessionState: PayabliLoggable {
    package var logDescription: String {
        diagnosticName
    }
}

/// A card network as a log record names it. The reader's brand is the processor's text, so only a known network
/// is written; any other value is `other` and none is `none`.
enum LoggedCardNetwork: String, CaseIterable, PayabliLoggable {
    case visa = "VISA"
    case mastercard = "MASTERCARD"
    case amex = "AMEX"
    case discover = "DISCOVER"
    case jcb = "JCB"
    case dinersClub = "DINERS"
    case unionPay = "UNIONPAY"
    case interac = "INTERAC"
    case other
    case none

    /// - Parameter brand: the brand the processor named, or nil.
    init(brand: String?) {
        guard let brand else {
            self = .none
            return
        }
        self = Self(rawValue: brand.uppercased()) ?? .other
    }
}

/// A gateway transaction state as a log record names it. The state is the processor's text, so only a known state
/// is written; any other value is `other` and none is `none`.
enum LoggedGatewayState: String, CaseIterable, PayabliLoggable {
    case authorized = "AUTHORIZED"
    case captured = "CAPTURED"
    case declined = "DECLINED"
    case voided = "VOIDED"
    case failed = "FAILED"
    case waiting = "WAITING"
    case other
    case none

    /// - Parameter state: the state the processor named, or nil.
    init(state: String?) {
        guard let state else {
            self = .none
            return
        }
        self = Self(rawValue: state.uppercased()) ?? .other
    }
}

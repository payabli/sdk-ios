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
enum LoggedCustomerField: Sendable, CaseIterable, PayabliLoggable {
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

/// Whether the caller set one customer field: its name, then `=[REDACTED]` when set or `=[nil]` when not.
struct CustomerFieldPresence: Sendable, PayabliLoggable {
    let field: LoggedCustomerField
    let isSet: Bool

    var logDescription: String {
        field.logDescription + (isSet ? "=[REDACTED]" : "=[nil]")
    }
}

/// A Payabli transaction id that only decoding the service's answer makes: 1 to 10 ASCII digits, `-`, then 32 hex digits,
/// written `paypoint=<digits, zeros kept> txn=<lowercase hex>`, or `txn=[unexpected]` for any other text. When the
/// paypoint's digits and the hex's leading digits make 12 or more, those leading digits are written `[REDACTED]`.
package struct TransactionId: Sendable, Equatable, Decodable, PayabliLoggable {
    /// The paypoint number before the `-`, or -1 when the text had another shape.
    private let paypoint: Int
    /// How many digits the paypoint was written with, leading zeros included.
    private let width: Int
    private let high: Int
    private let low: Int

    /// A parsed id's numbers: the paypoint, or -1 for another shape, and the hex halves' bit patterns.
    private struct Parts {
        let paypoint: Int
        let width: Int
        let high: Int
        let low: Int
    }

    /// Reads the id as the service sends it.
    ///
    /// - Parameter decoder: the decoder positioned at the id's value.
    package init(from decoder: any Decoder) throws {
        let parts = Self.parts(of: try decoder.singleValueContainer().decode(String.self))
        paypoint = parts.paypoint
        width = parts.width
        high = parts.high
        low = parts.low
    }

    /// Parses the text byte by byte, so only ASCII digits, `-` and hex digits are read.
    ///
    /// - Parameter text: the id as the answer carried it.
    /// - Returns: the id's numbers, with a paypoint of -1 for another shape.
    private static func parts(of text: String) -> Parts {
        let bytes = Array(text.utf8)
        let dash = bytes.firstIndex(of: 0x2D) ?? bytes.endIndex
        let head = bytes[..<dash]
        let guid = bytes.dropFirst(dash + 1)
        let isDigit = { (byte: UInt8) in (0x30 ... 0x39).contains(byte) }
        guard (1 ... 10).contains(head.count), head.allSatisfy(isDigit), dash < bytes.endIndex, guid.count == 32,
              let halves = hexHalves(of: Array(guid))
        else { return Parts(paypoint: -1, width: 0, high: 0, low: 0) }
        let paypoint = head.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        return Parts(
            paypoint: paypoint,
            width: head.count,
            high: Int(bitPattern: UInt(halves.high)),
            low: Int(bitPattern: UInt(halves.low))
        )
    }

    /// Reads 32 ASCII hex digits, either case, as two 64-bit halves.
    ///
    /// - Parameter bytes: exactly 32 bytes.
    /// - Returns: the halves, or nil when a byte is not a hex digit.
    private static func hexHalves(of bytes: [UInt8]) -> (high: UInt64, low: UInt64)? {
        var values: [UInt64] = []
        for byte in bytes {
            switch byte {
            case 0x30 ... 0x39: values.append(UInt64(byte - 0x30))
            case 0x41 ... 0x46: values.append(UInt64(byte - 0x41 + 10))
            case 0x61 ... 0x66: values.append(UInt64(byte - 0x61 + 10))
            default: return nil
            }
        }
        let fold = { (digits: ArraySlice<UInt64>) in digits.reduce(UInt64(0)) { $0 << 4 | $1 } }
        return (fold(values[0 ..< 16]), fold(values[16 ..< 32]))
    }

    package var logDescription: String {
        guard paypoint >= 0 else { return "txn=[unexpected]" }
        // The fewest digits that make a run a card number's length, as the record's digit check counts them.
        let cardNumberLength = 12
        let hex = { (half: Int) in
            let text = String(UInt64(UInt(bitPattern: half)), radix: 16)
            return String(repeating: "0", count: 16 - text.count) + text
        }
        let digits = String(paypoint)
        let written = "paypoint=" + String(repeating: "0", count: width - digits.count) + digits
        let guid = hex(high) + hex(low)
        let lead = guid.prefix { ("0" ... "9").contains($0) }
        guard width + lead.count >= cardNumberLength else { return written + " txn=" + guid }
        return written + " txn=[REDACTED]" + guid.dropFirst(lead.count)
    }
}

/// The card network a reader's answer names, from a closed set. A name outside it is `other`, and none is `absent`.
package enum CardNetwork: Sendable, CaseIterable, PayabliLoggable {
    case visa, mastercard, amex, discover, jcb, dinersClub, unionPay, other, absent

    /// Names the network, ignoring case, spaces and `_`, so no text from the answer is kept.
    ///
    /// - Parameter text: the network as the reader's answer spelled it, or nil.
    package init(parsing text: String?) {
        switch text.map(asciiKey) {
        case nil: self = .absent
        case "VISA": self = .visa
        case "MASTERCARD": self = .mastercard
        case "AMEX", "AMERICANEXPRESS": self = .amex
        case "DISCOVER": self = .discover
        case "JCB": self = .jcb
        case "DINERS", "DINERSCLUB": self = .dinersClub
        case "UNIONPAY": self = .unionPay
        default: self = .other
        }
    }

    package var logDescription: String {
        switch self {
        case .visa: "visa"
        case .mastercard: "mastercard"
        case .amex: "amex"
        case .discover: "discover"
        case .jcb: "jcb"
        case .dinersClub: "dinersClub"
        case .unionPay: "unionPay"
        case .other: "other"
        case .absent: "<nil>"
        }
    }
}

/// The state a reader's answer gives a transaction, from a closed set. A state outside it is `other`, and none is
/// `absent`.
package enum ReaderTransactionState: Sendable, CaseIterable, PayabliLoggable {
    case authorized, captured, declined, voided, waiting, other, absent

    /// Names the state as `String.uppercased()` spells it, so no text from the answer is kept.
    ///
    /// - Parameter text: the state as the reader's answer spelled it, or nil.
    package init(parsing text: String?) {
        switch text?.uppercased() {
        case nil: self = .absent
        case "AUTHORIZED": self = .authorized
        case "CAPTURED": self = .captured
        case "DECLINED": self = .declined
        case "VOIDED": self = .voided
        case "WAITING": self = .waiting
        default: self = .other
        }
    }

    package var logDescription: String {
        switch self {
        case .authorized: "AUTHORIZED"
        case .captured: "CAPTURED"
        case .declined: "DECLINED"
        case .voided: "VOIDED"
        case .waiting: "WAITING"
        case .other: "other"
        case .absent: "<nil>"
        }
    }
}

/// Uppercases ASCII letters and drops spaces and `_`; any other scalar is kept, so text outside ASCII matches no name.
///
/// - Parameter text: a name as an answer spelled it.
/// - Returns: the key the name is compared by.
private func asciiKey(_ text: String) -> String {
    var key = ""
    for scalar in text.unicodeScalars where scalar != " " && scalar != "_" {
        let isLower = ("a" ... "z").contains(scalar)
        key.unicodeScalars.append(isLower ? Unicode.Scalar(scalar.value - 0x20) ?? scalar : scalar)
    }
    return key
}

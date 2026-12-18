import Foundation
@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
@testable import PayabliSDKTapToPay
import PayabliSDKTelemetry
import XCTest

/// Every type a record may show is built here in every value it can take. Each holds only numbers, flags, static text,
/// payload-free enums and other listed loggables, and none writes the text it was built from.
final class LoggableStorageTests: XCTestCase {
    /// The types allowed to conform to `PayabliLoggable`. `Scripts/check-log-symbols.py` holds the same list.
    static let loggableTypes: Set<String> = [
        "PayabliSDKCore.PayabliErrorType", "PayabliSDKCore.PayabliLogger.Category", "PayabliSDKCore.LoggedCurrency",
        "PayabliSDKCore.HTTPMethod", "PayabliSDKCore.ErrorDomain", "PayabliSDKCore.ResponseCode",
        "PayabliSDKCore.RouteTemplate", "PayabliSDKCore.SdkState", "PayabliSDKTapToPay.PayabliTTPSessionState",
        "PayabliSDKTapToPay.CardNetwork", "PayabliSDKTapToPay.DeviceRoute", "PayabliSDKTapToPay.TransactionId",
        "PayabliSDKTapToPay.LoggedCustomerField", "PayabliSDKTapToPay.ReaderCredentialKey",
        "PayabliSDKTapToPay.CustomerFieldPresence", "PayabliSDKTapToPay.ReaderTransactionState"
    ]

    private static let sentinel = "4111111111111111"
    private static let hex = "3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"

    func testEveryLoggableTypeIsBuiltHere() throws {
        let built = try Set(Self.values().map { String(reflecting: type(of: $0)) })

        XCTAssertEqual(built, Self.loggableTypes)
    }

    func testEveryValueHoldsOnlyNumbersFlagsStaticTextAndClosedEnums() throws {
        for value in try Self.values() where !(value is PayabliTTPSessionState) {
            let problems = Self.problems(in: value, path: String(reflecting: type(of: value)), listed: Self.loggableTypes)
            XCTAssertEqual(problems, [])
        }
    }

    /// An optional number and a bridged one are refused, though a cast to `Int` reads each as a number, and so is a
    /// value with a mirror of its own, which shows the walk only the children it lists.
    func testTheWalkRefusesAnOptionalOrABridgedNumberOrAMirrorOfItsOwn() {
        let fixtures: [(value: any PayabliLoggable, problem: String)] = [
            (StoresOptionalNumber(), "StoresOptionalNumber.count holds a Swift.Optional<Swift.Int>"),
            (StoresBridgedNumber(), "StoresBridgedNumber.count holds a "),
            (ReflectsItsOwnMirror(), "ReflectsItsOwnMirror brings a mirror of its own")
        ]
        let listed = Self.loggableTypes.union(fixtures.map { String(reflecting: type(of: $0.value)) })

        for fixture in fixtures {
            let problems = Self.problems(in: fixture.value, path: "\(type(of: fixture.value))", listed: listed)
            XCTAssertEqual(problems.count, 1, "\(problems)")
            XCTAssertTrue(problems.allSatisfy { $0.hasPrefix(fixture.problem) }, "\(problems)")
        }
    }

    /// The session state carries text in its payloads, so its description is checked against its literals instead.
    func testEachSessionStateWritesOneOfItsLiterals() {
        let literals: Set = [
            "idle", "attesting_device", "fetching_config", "initializing_reader", "ready", "charging", "session_expired",
            "reinitializing", "pending_activation", "pending_terms", "failed"
        ]
        let states = Self.sessionStates()

        XCTAssertEqual(Set(states.map(Self.caseIndex)), Set(0 ..< 11))
        XCTAssertEqual(Set(states.map(\.logDescription)), literals)
    }

    func testNoValueWritesTheTextItWasBuiltFrom() throws {
        let built: [any PayabliLoggable] = try [
            ErrorDomain(of: NSError(domain: Self.sentinel, code: 1)),
            CardNetwork(parsing: Self.sentinel),
            ReaderTransactionState(parsing: Self.sentinel),
            PayabliTTPSessionState.pendingActivation(activationId: Self.sentinel)
        ] + Self.decoded([Self.sentinel], as: ResponseCode.self) + Self.decoded([Self.sentinel], as: TransactionId.self)

        for value in built {
            XCTAssertFalse(value.logDescription.contains(Self.sentinel), "\(type(of: value))")
            XCTAssertFalse(PayabliLogMessage("\(value)").rendered.contains("4111"), "\(type(of: value))")
        }
    }

    /// A dynamic cast reads conditional conformances too, so `Optional` or `Array` made loggable for `String` fails
    /// here, in a bundle that links every capability.
    func testNoTextTypeIsLoggable() {
        let textTypes: [(name: String, type: Any.Type)] = [
            ("String", String.self), ("Substring", Substring.self), ("Character", Character.self), ("Data", Data.self),
            ("URL", URL.self), ("UUID", UUID.self), ("String?", String?.self), ("[String]", [String].self)
        ]

        for textType in textTypes {
            XCTAssertFalse(textType.type is any PayabliLoggable.Type, "\(textType.name) is loggable")
        }
    }

    /// Walks a value that must be a number, a flag, static text, a payload-free listed enum, or a listed loggable whose
    /// stored properties are each one of those. A number's type is compared exactly, so an optional or a bridged one fails,
    /// and any other value with a mirror of its own fails, because that mirror chooses what the walk sees.
    ///
    /// - Parameter value: the value to walk.
    /// - Parameter path: where the value sits, for the problem's text.
    /// - Parameter listed: the names of the types allowed to conform.
    /// - Returns: one line per value that is none of those, empty when the whole value is allowed.
    private static func problems(in value: Any, path: String, listed: Set<String>) -> [String] {
        let allowed: [Any.Type] = [Bool.self, Int.self, Double.self, Decimal.self, StaticString.self]
        if allowed.contains(where: { $0 == type(of: value) }) {
            return []
        }
        let name = String(reflecting: type(of: value))
        let mirror = Mirror(reflecting: value)
        guard value is any PayabliLoggable, listed.contains(name) else {
            return ["\(path) holds a \(name)"]
        }
        if value is any CustomReflectable {
            return ["\(path) brings a mirror of its own"]
        }
        switch mirror.displayStyle {
        case .enum:
            return mirror.children.isEmpty ? [] : ["\(path) carries a payload"]
        case .struct:
            return mirror.children.flatMap { child in
                problems(in: child.value, path: "\(path).\(child.label ?? "_")", listed: listed)
            }
        default:
            return ["\(path) is a \(String(describing: mirror.displayStyle))"]
        }
    }

    /// - Returns: every value of every loggable type, those parsed from text built from the shapes the service sends
    ///   and from a card number.
    private static func values() throws -> [any PayabliLoggable] {
        var values: [any PayabliLoggable] = []
        values += PayabliErrorType.allCases as [any PayabliLoggable]
        values += PayabliLogger.Category.allCases as [any PayabliLoggable]
        values += LoggedCurrency.allCases as [any PayabliLoggable]
        values += HTTPMethod.allCases as [any PayabliLoggable]
        values += ErrorDomain.allCases as [any PayabliLoggable]
        values += try decoded(["D0329", "400", "0425", sentinel], as: ResponseCode.self)
        values += [RouteTemplate(stringLiteral: "/api/v2/MoneyIn/void/{transId}")] as [any PayabliLoggable]
        values += SdkState.allCases as [any PayabliLoggable]
        values += sessionStates() as [any PayabliLoggable]
        values += CardNetwork.allCases as [any PayabliLoggable]
        values += DeviceRoute.allCases as [any PayabliLoggable]
        values += try decoded(["3040-\(hex)", "7-\(hex.uppercased())", sentinel], as: TransactionId.self)
        values += LoggedCustomerField.allCases as [any PayabliLoggable]
        values += ReaderCredentialKey.allCases as [any PayabliLoggable]
        values += LoggedCustomerField.allCases.flatMap { field in
            [true, false].map { CustomerFieldPresence(field: field, isSet: $0) }
        } as [any PayabliLoggable]
        values += ReaderTransactionState.allCases as [any PayabliLoggable]
        return values
    }

    /// - Returns: one session state per case, each payload carrying the sentinel where it holds text.
    private static func sessionStates() -> [PayabliTTPSessionState] {
        [
            .idle, .attestingDevice, .fetchingConfig, .initializingReader(percent: 41), .initializingReader(percent: nil),
            .ready, .sessionExpired, .reinitializing, .pendingActivation(activationId: sentinel), .pendingTerms
        ] + PayabliTTPFailureReason.allCases.map { .failed(reason: $0) }
            + TapToPayChargeActivity.allCases.map { .charging(activity: $0) }
    }

    /// Numbers each case, so a new case does not compile until it is numbered and then fails until it is built.
    ///
    /// - Parameter state: a session state.
    /// - Returns: its case's number.
    private static func caseIndex(_ state: PayabliTTPSessionState) -> Int {
        switch state {
        case .idle: 0
        case .attestingDevice: 1
        case .fetchingConfig: 2
        case .initializingReader: 3
        case .ready: 4
        case .sessionExpired: 5
        case .reinitializing: 6
        case .pendingActivation: 7
        case .failed: 8
        case .pendingTerms: 9
        case .charging: 10
        }
    }

    /// - Parameter texts: the values as an answer would carry them.
    /// - Parameter type: the type to decode each as.
    /// - Returns: each value decoded from a JSON array.
    private static func decoded<T: Decodable & PayabliLoggable>(_ texts: [String], as type: T.Type) throws -> [any PayabliLoggable] {
        try JSONDecoder().decode([T].self, from: JSONSerialization.data(withJSONObject: texts))
    }
}

/// Stores an optional number, which no loggable type may hold.
private struct StoresOptionalNumber: PayabliLoggable {
    let count: Int? = 5
    var logDescription: String {
        "count"
    }
}

/// Stores text its own mirror leaves out, which no loggable type may do.
private struct ReflectsItsOwnMirror: PayabliLoggable, CustomReflectable {
    let count = 5
    let text = "hidden"
    var logDescription: String {
        "count"
    }

    var customMirror: Mirror {
        Mirror(self, children: ["count": count])
    }
}

/// Stores a bridged number, which no loggable type may hold.
private struct StoresBridgedNumber: PayabliLoggable {
    let count = NSNumber(value: 5)
    var logDescription: String {
        "count"
    }
}

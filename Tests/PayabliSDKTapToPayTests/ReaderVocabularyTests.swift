@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// The reader's network and state are read into closed sets, so a record writes one of a fixed list of names.
final class ReaderVocabularyTests: XCTestCase {
    func testEachNetworkSpellingIsNamed() {
        let rows: [(String?, CardNetwork)] = [
            ("VISA", .visa), ("Visa", .visa), ("visa", .visa), ("MASTERCARD", .mastercard), ("Mastercard", .mastercard),
            ("AMEX", .amex), ("American Express", .amex), ("AMERICAN_EXPRESS", .amex), ("Discover", .discover),
            ("JCB", .jcb), ("Diners Club", .dinersClub), ("DINERS", .dinersClub), ("UnionPay", .unionPay),
            ("UNION_PAY", .unionPay), (nil, .absent), ("", .other), ("Jane Smith", .other), ("4111111111111111", .other),
            ("ＶＩＳＡ", .other), ("VİSA", .other), ("VISA\n", .other)
        ]
        for (text, expected) in rows {
            XCTAssertEqual(CardNetwork(parsing: text), expected, text.debugDescription)
        }
    }

    func testEachStateSpellingIsNamed() {
        let rows: [(String?, ReaderTransactionState)] = [
            ("AUTHORIZED", .authorized), ("Captured", .captured), ("declined", .declined), ("VOIDED", .voided),
            ("WAITING", .waiting), (nil, .absent), ("", .other), ("PENDING", .other), ("4111111111111111", .other),
            ("ＣＡＰＴＵＲＥＤ", .other)
        ]
        for (text, expected) in rows {
            XCTAssertEqual(ReaderTransactionState(parsing: text), expected, text.debugDescription)
        }
    }

    /// Every case's text is fixed: a sentinel is parsed as `other`, and each case still writes its own literal.
    func testEachCaseWritesItsLiteral() {
        XCTAssertEqual(CardNetwork(parsing: "4111111111111111"), .other)
        XCTAssertEqual(ReaderTransactionState(parsing: "4111111111111111"), .other)
        let networks: [CardNetwork: String] = [
            .visa: "visa", .mastercard: "mastercard", .amex: "amex", .discover: "discover", .jcb: "jcb",
            .dinersClub: "dinersClub", .unionPay: "unionPay", .other: "other", .absent: "<nil>"
        ]
        let states: [ReaderTransactionState: String] = [
            .authorized: "AUTHORIZED", .captured: "CAPTURED", .declined: "DECLINED", .voided: "VOIDED",
            .waiting: "WAITING", .other: "other", .absent: "<nil>"
        ]

        XCTAssertEqual(Set(networks.keys), Set(CardNetwork.allCases))
        XCTAssertEqual(Set(states.keys), Set(ReaderTransactionState.allCases))
        for network in CardNetwork.allCases {
            XCTAssertEqual(PayabliLogMessage("\(network)").rendered, networks[network])
        }
        for state in ReaderTransactionState.allCases {
            XCTAssertEqual(PayabliLogMessage("\(state)").rendered, states[state])
        }
    }
}

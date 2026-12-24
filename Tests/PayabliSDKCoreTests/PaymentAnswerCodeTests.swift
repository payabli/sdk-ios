@testable import PayabliSDKCore
import XCTest

/// What each service code says about a payment, whatever status carries it.
final class PaymentAnswerCodeTests: XCTestCase {
    private static let statuses = [200, 400, 401, 402, 409, 422, 500]

    private static let codes: [(code: String, expected: PaymentAnswerCode?)] = [
        ("D0200", .payerRefused(code: "D0200")),
        ("D1004", .payerRefused(code: "D1004")),
        ("E9005", .payerRefused(code: "E9005")),
        ("E9051", .payerRefused(code: "E9051")),
        ("E9060", .outcomeOpen(code: "E9060", type: .unknown)),
        ("E9999", .outcomeOpen(code: "E9999", type: .serverError)),
        ("A0001", nil),
        ("E1001", nil),
        ("e9060", nil),
        (" E9060", nil),
        ("d0329", nil),
        ("", nil)
    ]

    func testACodeReadsTheSameAtEveryStatus() {
        for (code, expected) in Self.codes {
            XCTAssertEqual(PaymentAnswerCode(code: code), expected, code)
            for status in Self.statuses {
                XCTAssertEqual(PaymentAnswerCode(Self.answer(status, code: code)), expected, "\(code) at \(status)")
            }
        }
    }

    func testABodyThatNamesNoCodeDecidesNothing() {
        for body in ["", "{}", "not json", #"{"code":null}"#, #"{"code":9005}"#] {
            let answer = PayabliResponse(statusCode: 401, headers: [:], body: Data(body.utf8))
            XCTAssertNil(PaymentAnswerCode(answer), body)
        }
    }

    func testEachTransportCheckAnswersOnlyFor401() {
        for (code, expected) in Self.codes {
            for status in Self.statuses {
                let answer = Self.answer(status, code: code)
                var refuses = false
                var open = false
                if status == 401, let expected {
                    switch expected {
                    case .payerRefused: refuses = true
                    case .outcomeOpen: open = true
                    }
                }
                XCTAssertEqual(PaymentAnswerCode.isPayerRefusalAnswered401(answer), refuses, "\(code) at \(status)")
                XCTAssertEqual(PaymentAnswerCode.isOpenOutcomeAnswered401(answer), open, "\(code) at \(status)")
            }
        }
    }

    func testOnlyAnACodeIsAnApprovalAndOnlyADCodeIsADecline() {
        let codes: [(code: String, approval: Bool, decline: Bool)] = [
            ("A01", true, false),
            ("A0001", true, false),
            ("D05", false, true),
            ("D0200", false, true),
            ("E99", false, false),
            ("E9005", false, false),
            ("E9051", false, false),
            ("E9060", false, false),
            ("a0001", false, false),
            ("d0329", false, false),
            (" A0001", false, false),
            ("", false, false)
        ]
        for (code, approval, decline) in codes {
            XCTAssertEqual(PaymentAnswerCode.isApproval(code), approval, code)
            XCTAssertEqual(PaymentAnswerCode.isDecline(code), decline, code)
            let envelope = PayabliV2Envelope<String>(code: code)
            XCTAssertEqual(envelope.isApproved, approval, code)
            XCTAssertEqual(envelope.isDeclined, decline, code)
        }
    }

    private static func answer(_ status: Int, code: String) -> PayabliResponse {
        PayabliResponse(statusCode: status, headers: [:], body: Data(#"{"code":"\#(code)"}"#.utf8))
    }
}

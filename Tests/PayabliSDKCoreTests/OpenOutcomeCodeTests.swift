@testable import PayabliSDKCore
import XCTest

/// The codes that leave a payment's outcome open, read from an answer's body whatever its status.
final class OpenOutcomeCodeTests: XCTestCase {
    func testEachOpenCodeReportsItsTypeAtAnyStatus() {
        for status in [200, 400, 401, 409, 500] {
            XCTAssertEqual(openOutcomeType(of: Self.answer(status, code: "E9060")), .unknown, "\(status)")
            XCTAssertEqual(openOutcomeType(of: Self.answer(status, code: "E9999")), .serverError, "\(status)")
            XCTAssertTrue(carriesOpenOutcomeCode(Self.answer(status, code: "E9060")), "\(status)")
        }
    }

    func testAnyOtherCodeOrNoBodyIsNotOpen() {
        for code in ["E9005", "E1001", "A0001", "e9060", " E9060"] {
            XCTAssertNil(openOutcomeType(of: Self.answer(401, code: code)), code)
            XCTAssertFalse(carriesOpenOutcomeCode(Self.answer(401, code: code)), code)
        }
        XCTAssertNil(openOutcomeType(of: PayabliResponse(statusCode: 401, headers: [:], body: Data())))
    }

    func testEachTransportPredicateAnswersOnlyFor401() {
        for status in [200, 400, 409, 500] {
            for code in ["E9060", "E9999", "E9005", "E9051", "D0200"] {
                XCTAssertFalse(isOpenOutcomeAnswered401(Self.answer(status, code: code)), "\(code) at \(status)")
                XCTAssertFalse(isPayerRefusalAnswered401(Self.answer(status, code: code)), "\(code) at \(status)")
            }
        }
        for code in ["E9060", "E9999"] {
            XCTAssertTrue(isOpenOutcomeAnswered401(Self.answer(401, code: code)), code)
            XCTAssertFalse(isPayerRefusalAnswered401(Self.answer(401, code: code)), code)
        }
        for code in ["E9005", "E9051", "D0200", "D1004"] {
            XCTAssertTrue(isPayerRefusalAnswered401(Self.answer(401, code: code)), code)
            XCTAssertFalse(isOpenOutcomeAnswered401(Self.answer(401, code: code)), code)
        }
    }

    private static func answer(_ status: Int, code: String) -> PayabliResponse {
        PayabliResponse(statusCode: status, headers: [:], body: Data(#"{"code":"\#(code)"}"#.utf8))
    }
}

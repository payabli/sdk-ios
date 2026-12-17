import Foundation
@testable import PayabliSDKCore
import XCTest

/// What each kind of value a log record may carry renders as. A `String` that is not passed as `safe:` has no
/// overload to reach, so its refusal is a build failure rather than a case here.
final class PayabliLogMessageTests: XCTestCase {
    func testALiteralIsTakenAsWritten() {
        let message: PayabliLogMessage = "session_state state=ready"

        XCTAssertEqual(message.rendered, "session_state state=ready")
    }

    /// A runtime `String` cannot become a literal part, so no reference to an initializer builds a record from one.
    func testTheLiteralPartsAreStaticStrings() {
        XCTAssertTrue(PayabliLogMessage.StringLiteralType.self == StaticString.self)
        XCTAssertTrue(PayabliLogMessage.StringInterpolation.StringLiteralType.self == StaticString.self)
    }

    func testJoinedMessagesKeepBothTexts() {
        let message: PayabliLogMessage = "count=\(2)" + " state=\(SdkState.reinitializeRequired)"

        XCTAssertEqual(message.rendered, "count=2 state=reinitialize_required")
    }

    func testEachHTTPMethodIsLoggedByItsWireName() {
        for method in HTTPMethod.allCases {
            let message: PayabliLogMessage = "method=\(method)"

            XCTAssertEqual(message.rendered, "method=\(method.rawValue)")
        }
    }

    func testEachErrorTypeIsLoggedByItsCode() {
        for type in PayabliErrorType.allCases {
            let message: PayabliLogMessage = "type=\(type)"

            XCTAssertEqual(message.rendered, "type=\(type.rawValue)")
        }
    }

    func testEachSdkStateIsLoggedByItsName() {
        let states: [(SdkState, String)] = [
            (.uninitialized, "uninitialized"),
            (.ready, "ready"),
            (.reinitializeRequired, "reinitialize_required")
        ]

        for (state, name) in states {
            let message: PayabliLogMessage = "state=\(state)"

            XCTAssertEqual(message.rendered, "state=\(name)")
        }
    }

    func testNumbersAndFlagsRenderAsTheirValues() {
        let count = 3
        let missing: Int? = nil
        let wait = 1.5
        let amount = Decimal(string: "12.34")!
        let approved = true

        let message: PayabliLogMessage = "c=\(count) m=\(missing) w=\(wait) a=\(amount) ok=\(approved)"

        XCTAssertEqual(message.rendered, "c=3 m=nil w=1.5 a=12.34 ok=true")
    }

    func testEachCoreVocabularyRendersItsOwnName() {
        let message: PayabliLogMessage = "\(HTTPMethod.patch) \(PayabliErrorType.networkError) \(SdkState.reinitializeRequired)"

        XCTAssertEqual(message.rendered, "PATCH NETWORK_ERROR reinitialize_required")
    }

    func testASafeStringRendersVerbatim() {
        let route = "/api/v2/MoneyIn/update/{transId}"

        let message: PayabliLogMessage = "→ \(safe: route)"

        XCTAssertEqual(message.rendered, "→ /api/v2/MoneyIn/update/{transId}")
    }

    func testJoinedMessagesKeepBothHalvesInOrder() {
        let status = 401
        let message: PayabliLogMessage = "recovery declined" + " (\(HTTPMethod.post) \(status))"

        XCTAssertEqual(message.rendered, "recovery declined (POST 401)")
    }

    func testAMessageInterpolatedIntoAnotherRendersItsText() {
        let phase: PayabliLogMessage = "before-attempt"

        let message: PayabliLogMessage = "operation exceeded its total timeout (\(phase))"

        XCTAssertEqual(message.rendered, "operation exceeded its total timeout (before-attempt)")
    }

    func testAnIdentifierIsWrittenOnlyWhenItHasAnIdentifiersShape() {
        let written = ["A01", "TXN-LOG-CONTENT", "227-3f9a_b.c", "NSURLErrorDomain", "12345678901", String(repeating: "a", count: 64)]
        for value in written {
            XCTAssertEqual(PayabliLogMessage("code=\(identifier: value)").rendered, "code=\(value)", value)
        }

        let refused = [
            "", "4111111111111111", "card 4111 1111 1111 1111", "411111111111", "Declined: name on card",
            "line\nbreak", "quote\"d", "a,b", "a/b", "{\"k\":1}", "<x/>", "Ünïcode", String(repeating: "a", count: 65)
        ]
        for value in refused {
            XCTAssertEqual(PayabliLogMessage("code=\(identifier: value)").rendered, "code=[unexpected]", value)
        }

        XCTAssertEqual(PayabliLogMessage("code=\(identifier: nil)").rendered, "code=<nil>")
    }

    func testATransactionIdIsWrittenOnlyInTheFormTheServiceMints() {
        let written = [
            "123-4111111111111111aaaaaaaaaaaaaaaa", "1-0123456789abcdef0123456789abcdef",
            "1234567890-3f9a2b1c-4d5e-6f70-8192-a3b4c5d6e7f8"
        ]
        for value in written {
            XCTAssertEqual(PayabliLogMessage("id=\(transactionId: value)").rendered, "id=\(value)", value)
        }

        let refused = [
            "", "4111111111111111", "TXN-LOG-CONTENT", "123-4111111111111111AAAAAAAAAAAAAAAA",
            "123-4111111111111111aaaaaaaaaaaaaaa", "123-4111111111111111aaaaaaaaaaaaaaaaa",
            "12345678901-0123456789abcdef0123456789abcdef", "-0123456789abcdef0123456789abcdef",
            "1a-0123456789abcdef0123456789abcdef", "123-0123456789abcdef0123456789abcdef-",
            "123-3f9a2b1c-4d5e-6f70-8192a3b4c5d6e7f8", "123-3f9a2b1c4d5e-6f70-8192-a3b4c5d6e7f8",
            "123-0123456789abcdef0123456789abcdeg", "123 0123456789abcdef0123456789abcdef"
        ]
        for value in refused {
            XCTAssertEqual(PayabliLogMessage("id=\(transactionId: value)").rendered, "id=[unexpected]", value)
        }

        XCTAssertEqual(PayabliLogMessage("id=\(transactionId: nil)").rendered, "id=<nil>")
    }

    func testTheLoggerHandsTheSinkTheRenderedText() {
        let sink = RecordingLogSink()

        PayabliLogger(category: .network, sink: sink).warning("refused status=\(429)")

        XCTAssertEqual(sink.records.map(\.message), ["refused status=429"])
    }
}

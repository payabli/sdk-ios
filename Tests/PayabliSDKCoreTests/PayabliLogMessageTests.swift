import Foundation
@testable import PayabliSDKCore
import XCTest

/// What each kind of value a log record may carry renders as. A `String` that is not passed as `identifier:` has no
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

    func testEachLoggerCategoryIsLoggedByItsSubsystemCategory() {
        for category in PayabliLogger.Category.allCases {
            let message: PayabliLogMessage = "category=\(category)"

            XCTAssertEqual(message.rendered, "category=\(category.rawValue)")
        }
    }

    func testNumbersAndFlagsRenderAsTheirValues() {
        let count = 3
        let missing: Int? = nil
        let wait = 1.5
        let amount = Decimal(string: "12.34")!
        let approved = true

        let message: PayabliLogMessage = "c=\(count) m=\(missing) w=\(wait) a=\(amount) ok=\(approved)"

        XCTAssertEqual(message.rendered, "c=3 m=nil w=1.500 a=12.34 ok=true")
    }

    func testEachCoreVocabularyRendersItsOwnName() {
        let message: PayabliLogMessage = "\(HTTPMethod.patch) \(PayabliErrorType.networkError) \(SdkState.reinitializeRequired)"

        XCTAssertEqual(message.rendered, "PATCH NETWORK_ERROR reinitialize_required")
    }

    func testARouteRendersItsTemplate() {
        let route: RouteTemplate = "/api/v2/MoneyIn/update/{transId}"

        let message: PayabliLogMessage = "→ \(route)"

        XCTAssertEqual(message.rendered, "→ /api/v2/MoneyIn/update/{transId}")
    }

    func testAListOfLoggablesIsWrittenCommaSeparated() {
        let message: PayabliLogMessage = "methods: \([HTTPMethod.get, .post])"

        XCTAssertEqual(message.rendered, "methods: GET, POST")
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

    // MARK: - No card number reaches the sink

    /// One row per way a run of digits can enter a record. Each sentinel's last four digits appear nowhere else in its
    /// record, so the sweep's tail check cannot match the record's own text.
    func testNoCardNumberSurvivesAnyEntryPoint() {
        let optionalPan: Int? = 4_111_111_111_113_068
        let lhs: PayabliLogMessage = "a=\(411_111)"
        let rhs: PayabliLogMessage = "\(119_468)"
        let nested: PayabliLogMessage = "id=\(411_111)"
        let rows: [(name: String, message: PayabliLogMessage, sentinel: String, marker: String)] = [
            ("Int", "pan=\(4_111_111_111_117_384)", "4111111111117384", "[REDACTED]"),
            ("negative Int", "pan=\(-4_111_111_111_112_951)", "4111111111112951", "[REDACTED]"),
            ("Int?", "pan=\(optionalPan)", "4111111111113068", "[REDACTED]"),
            ("Decimal fraction", "a=\(Decimal(string: "0.411111115823")!)", "411111115823", "[REDACTED]"),
            ("identifier, dashes", "id=\(identifier: "4111-1111-1111-6290")", "4111-1111-1111-6290", "[unexpected]"),
            ("identifier, underscores", "id=\(identifier: "4111_1111_1111_7012")", "4111_1111_1111_7012", "[unexpected]"),
            ("identifier, dots", "id=\(identifier: "4111.1111.1111.7135")", "4111.1111.1111.7135", "[unexpected]"),
            ("identifier, spaces", "id=\(identifier: "4111 1111 1111 7246")", "4111 1111 1111 7246", "[unexpected]"),
            ("two adjacent Ints", "pan=\(411_111)\(118_357)", "411111118357", "[REDACTED]"),
            ("joined with +", lhs + rhs, "411111119468", "[REDACTED]"),
            ("a loggable", "v=\(LeakingLoggable("4111111111110579"))", "4111111111110579", "[REDACTED]"),
            ("fullwidth digits", "v=\(LeakingLoggable("４１１１１１１１１１１１２６８０"))", "４１１１１１１１１１１１２６８０", "[REDACTED]"),
            ("Arabic-Indic digits", "v=\(LeakingLoggable("٤١١١١١١١١١١١٣٧٩١"))", "٤١١١١١١١١١١١٣٧٩١", "[REDACTED]"),
            ("mixed scripts", "v=\(LeakingLoggable("4111١١١١１１１１4802"))", "4111١١١١１１１１4802", "[REDACTED]"),
            ("gap of 3", "v=\(LeakingLoggable("4111 - 1111 - 1111 - 5913"))", "4111 - 1111 - 1111 - 5913", "[REDACTED]"),
            ("gap of 2", "v=\(LeakingLoggable("4111--1111--1111--6731"))", "4111--1111--1111--6731", "[REDACTED]"),
            ("newline", "v=\(LeakingLoggable("4111\n1111\n1111\n6024"))", "4111\n1111\n1111\n6024", "[REDACTED]"),
            (
                "zero-width space",
                "v=\(LeakingLoggable("4111\u{200B}1111\u{200B}1111\u{200B}8590"))",
                "4111\u{200B}1111\u{200B}1111\u{200B}8590",
                "[REDACTED]"
            ),
            ("literal then interpolation", "ref123456\(789_012)", "123456789012", "[REDACTED]"),
            ("interpolation then literal", "\(123_456)789013 done", "123456789013", "[REDACTED]"),
            ("interleaved groups", "\(4111) \(1111) \(1111) \(8146)", "4111 1111 1111 8146", "[REDACTED]"),
            ("nested message then Int", "\(nested)\(118_259)", "411111118259", "[REDACTED]"),
            ("Double", "d=\(4_111_111_111_119_357.0)", "4111111111119357", "[REDACTED]"),
            ("huge Double", "d=\(1e300)", "100000000000", "[REDACTED]")
        ]

        for row in rows {
            let sink = RecordingLogSink()
            PayabliLogger(category: .core, sink: sink).info(row.message)

            XCTAssertTrue(row.message.rendered.contains(row.marker), "\(row.name): \(row.message.rendered)")
            XCTAssertEqual(sweepLog(for: [row.sentinel], in: sink.records), .absent, "\(row.name): \(row.message.rendered)")
        }
    }

    func testADoubleThatIsNotANumberRendersItsName() {
        XCTAssertEqual(PayabliLogMessage("d=\(Double.nan) i=\(Double.infinity)").rendered, "d=NaN i=INF")
    }

    // MARK: - What must survive

    func testWhatMustSurviveSurvives() {
        let rows: [(message: PayabliLogMessage, expected: String)] = [
            ("at=2026-12-11T10:15:30.123Z", "at=2026-12-11T10:15:30.123Z"),
            ("sdk=\(identifier: "0.3.0")", "sdk=0.3.0"),
            ("status=\(200) bytes=\(1234) ms=\(5678)", "status=200 bytes=1234 ms=5678"),
            ("attempt \(3) of \(5)", "attempt 3 of 5"),
            ("id=\(identifier: "6F9619FF-8B86-D011-B42D-00C04FC964FF")", "id=6F9619FF-8B86-D011-B42D-00C04FC964FF"),
            ("id=\(identifier: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")", "id=E621E1F8-C36C-495A-93FC-0C247A3E6E5F"),
            ("txn=\(identifier: "3a7f21c9e0b84d5f9a6e2c1b7d0f4e38")", "txn=3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"),
            ("txn=\(identifier: "227-3f9a_b.c")", "txn=227-3f9a_b.c"),
            ("wait=\(1.2345678901234567)", "wait=1.235")
        ]

        for row in rows {
            XCTAssertEqual(row.message.rendered, row.expected)
        }
    }

    func testElevenDigitsSurviveAndTwelveDoNot() {
        XCTAssertEqual(PayabliLogMessage("n=\(12_345_678_901)").rendered, "n=12345678901")
        XCTAssertEqual(PayabliLogMessage("n=\(123_456_789_012)").rendered, "n=[REDACTED]")

        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "12345678901")").rendered, "id=12345678901")
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "123456789012")").rendered, "id=[unexpected]")
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "1234-5678-901")").rendered, "id=1234-5678-901")
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "1234-5678-9012")").rendered, "id=[unexpected]")
    }

    func testATaggedTokenOrJwsIsNotAnIdentifier() {
        for tag in ["pyb_", "rt_", "at_", "act_", "sk_", "pk_", "eyJ"] {
            for value in [tag + "Q7xk", tag.uppercased() + "Q7xk", tag.lowercased() + "Q7xk"] {
                XCTAssertEqual(PayabliLogMessage("v=\(identifier: value)").rendered, "v=[unexpected]", value)
            }
        }

        for value in ["start_charge", "transact_x", "task_y", "format_x"] {
            XCTAssertEqual(PayabliLogMessage("v=\(identifier: value)").rendered, "v=\(value)", value)
        }
    }

    /// A letter ends a run, so twelve or more digits with a letter between each group are written. A card number is
    /// not written with letters between its digits.
    func testALetterInterleavedRunPassesIdentifierByDecision() {
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "4111a1111b1111c1111")").rendered, "id=4111a1111b1111c1111")
    }

    func testTheLoggerHandsTheSinkTheRenderedText() {
        let sink = RecordingLogSink()

        PayabliLogger(category: .network, sink: sink).warning("refused status=\(429)")

        XCTAssertEqual(sink.records.map(\.message), ["refused status=429"])
    }
}

/// A loggable whose description is fixed text, standing in for a conformance that returns more than its cases.
private struct LeakingLoggable: PayabliLoggable {
    let logDescription: String

    init(_ text: String) {
        logDescription = text
    }
}

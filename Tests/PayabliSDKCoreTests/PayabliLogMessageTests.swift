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

    func testEachCurrencyIsLoggedByItsCode() {
        let table: [PayabliCurrency: String] = [.usd: "USD"]

        XCTAssertEqual(Set(table.keys), Set(PayabliCurrency.allCases))
        for currency in PayabliCurrency.allCases {
            XCTAssertEqual(PayabliLogMessage("\(currency)").rendered, table[currency])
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

    func testARecordJoinedAfterItsOwnCheckIsCheckedAgainAsOne() {
        let head: PayabliLogMessage = "pan=\(411_111_111_111)"

        XCTAssertEqual((head + "\(7384)").rendered, "pan=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("\(head)\(7384)").rendered, "pan=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("\(PayabliLogMessage("\(head)"))\(7384)").rendered, "pan=[REDACTED]")
    }

    func testAGenericHelperOverALoggableIsCheckedWithWhatFollowsIt() {
        func described<T: PayabliLoggable>(_ value: T) -> PayabliLogMessage {
            "\(value)"
        }

        XCTAssertEqual(PayabliLogMessage("\(described(LeakingLoggable("pan=4111111")))\(11117384)").rendered, "pan=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("\([LeakingLoggable("pan=41111111")])\(1111)").rendered, "pan=[REDACTED]")
    }

    /// A message is not a loggable, so neither the list overload nor a generic helper can take its checked text.
    func testAMessageIsNotALoggable() {
        XCTAssertFalse(PayabliLogMessage.self is any PayabliLoggable.Type)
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
            ("gap of 4", "v=\(LeakingLoggable("4111----1111----1111----3157"))", "4111----1111----1111----3157", "[REDACTED]"),
            (
                "gap of 10",
                "v=\(LeakingLoggable("4111-_-_-_-_-1111-_-_-_-_-1111-_-_-_-_-4268"))",
                "4111-_-_-_-_-1111-_-_-_-_-1111-_-_-_-_-4268",
                "[REDACTED]"
            ),
            ("superscript digits", "v=\(LeakingLoggable("⁴¹¹¹¹¹¹¹¹¹¹¹⁵⁶⁷⁸"))", "⁴¹¹¹¹¹¹¹¹¹¹¹⁵⁶⁷⁸", "[REDACTED]"),
            ("dashed, after =", "id=\(LeakingLoggable("4111-1111-1111-9301"))", "4111-1111-1111-9301", "[REDACTED]"),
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
            ("id=\(identifier: "6F9619FF-8B86-1011-1420-00C04FC964FF")", "id=6F9619FF-8B86-1011-1420-00C04FC964FF"),
            ("txn=\(identifier: "227-3f9a_b.c")", "txn=227-3f9a_b.c"),
            ("wait=\(1.2345678901234567)", "wait=1.235")
        ]

        for row in rows {
            XCTAssertEqual(row.message.rendered, row.expected)
        }
    }

    /// Fixed version-4 UUIDs, none holding 12 digits in a row.
    func testFixedUUIDsAreWrittenAsTheyAre() {
        let uuids = [
            "FE7984C4-AA93-4F1E-8F92-77A3898B7632",
            "CED80BDE-B2C7-4F2F-84DA-39CD7FDD812A",
            "122F072D-73B0-4071-BA28-5F7E3001887E",
            "025AA188-8074-48DC-97C8-4A6B7CB83047",
            "061DE7C8-5F12-467C-B56C-213C5E86F96C",
            "98A4DEA8-7567-4C1D-AE6E-44BBD717EFBA",
            "4A4C55C5-31C8-47C6-B46C-FDF3EB78860A",
            "158FE3A7-999E-44B0-A59E-071DEB0A609A",
            "5A1656FE-5A3B-42CA-AE04-EAE3D1BB2BF8",
            "5F59C6EA-8DDC-4DE8-8D5E-5F63043936C4",
            "17DDE0BC-9FBA-47D1-BD5B-F9D7B52EF1BD",
            "B02853C9-4513-47DB-9B50-35A5D0B18383",
            "248DB210-211D-43EB-8614-E2F8A2D501A8",
            "C45D36A4-7385-4731-A6BF-5E6C82CA95F4",
            "95D2EEA4-B183-450D-9AB3-5FB1159C0E0D",
            "6AA76F7B-67B5-45D8-8355-B3282787DA53",
            "8ADED1F2-CE26-47E1-8BB5-7382E1753A7F",
            "06BFAC92-218E-4AB3-95D9-DB9332AC6E19",
            "69A05AD7-3BE3-4F8B-9332-B42834888D3D",
            "B8E5C31C-B57D-42DE-920E-669A86E5A899",
            "3070A7CD-A818-4173-9D2D-4705F654CB31",
            "55BADBAA-E0C5-48BF-A227-9B0EB947F1B3",
            "881B7A1D-6F18-4267-95C9-3800A0A872A2",
            "03FCEB29-71B4-48C8-97D9-2EE863E8F763",
            "8C8358AD-21B2-41F2-A9B5-EF80FCAE4987",
            "CAED7931-DC96-418A-9DDF-1D768C816F0E",
            "B4300A8A-AF4A-4BF1-B25B-51B871B08A5A",
            "579D9460-A980-4A85-A9A6-C4F598742192",
            "E1782BF8-5F2F-4E64-9E76-F6CE207B9D18",
            "EF1BB2E5-53E3-4877-A6E1-9ADCB78AE52C",
            "D1296C2A-1245-4F50-BF48-560046A4F011",
            "278C2DAF-8845-49E9-95D9-B69DBB9B25CC",
            "44F9A276-5B9A-4D8F-91B9-0A9378D5242D",
            "BFB69A58-2458-4F4D-BCD4-1FFBD5A981D0",
            "8B39214D-1477-4A01-ABA4-AD45B535B9CF",
            "A07EC923-0A0F-4782-8951-5B33526974D0",
            "1799AB2E-1D94-45C0-96CC-4435F4C81ABA",
            "6204F725-DED2-48C8-B546-4C0BB4CC25FA",
            "8D0214D7-565B-4F3F-97BC-1E006CC8CC2B",
            "71E3A8D4-C1D5-4937-AC05-2C5D179BC150",
            "6BAD4217-ACEB-4D4B-90FA-0436E9086FBB",
            "21A62811-E857-4B0F-B1C9-1CB6D5332D69",
            "DC926301-59B8-4A0E-B1BB-F7224A212506",
            "4EF116F3-A9E8-4A9F-AD6B-BE8B48DB2DA2",
            "FDFEDD04-51DE-4042-9356-0EF241FEEA37",
            "F802966C-70DC-4207-8D7B-F1CB98D64C14",
            "B8A42686-6E30-4FA8-BA8F-8E9D2B38FB1D",
            "03E84CCA-74D6-45D1-A94B-CD95ACE587C7",
            "B13D889E-8CD6-428D-B945-3B407EC49C06"
        ]

        for uuid in uuids {
            XCTAssertEqual(PayabliLogMessage("id=\(identifier: uuid)").rendered, "id=\(uuid)")
        }
    }

    /// 13 digits run from right after a dash to the next letter, so the run is not letter-bounded.
    func testAUUIDWhoseDigitRunStartsAfterADashIsRefused() {
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "1001CDAF-4820-4329-9647-7C846458558B")").rendered, "id=[unexpected]")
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

        for value in ["-pyb_Q7xk", "_eyJhbGc", ".sk_x", "abc-at_x", "order.RT_x", "a_ACT_b", "x-pk_y"] {
            XCTAssertEqual(PayabliLogMessage("v=\(identifier: value)").rendered, "v=[unexpected]", value)
        }

        for value in ["start_charge", "transact_x", "task_y", "format_x", "desk_y", "chat_z"] {
            XCTAssertEqual(PayabliLogMessage("v=\(identifier: value)").rendered, "v=\(value)", value)
        }
    }

    /// A letter ends a run, and a run with a letter directly on both sides needs 12 digits in a row to be refused.
    func testALetterInterleavedRunPassesIdentifierByDecision() {
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "4111a1111b1111c1111")").rendered, "id=4111a1111b1111c1111")
        XCTAssertEqual(PayabliLogMessage("id=\(identifier: "x4111-1111-1111-1111y")").rendered, "id=x4111-1111-1111-1111y")
        XCTAssertEqual(PayabliLogMessage("v=\(LeakingLoggable("x4111-1111-1111-1111y"))").rendered, "v=x4111-1111-1111-1111y")
    }

    /// Marks, invisible fillers and dash-like letters outside ASCII are gaps, so they join the groups around them.
    func testOnlyAnAsciiLetterEndsADigitRun() {
        let gaps = ["\u{0345}", "\u{064B}", "\u{05B0}", "\u{3164}", "\u{115F}", "\u{1160}", "\u{FFA0}", "\u{30FC}", "\u{0640}", "\u{FF70}", "é"]
        for gap in gaps {
            let text = ["4111", "1111", "1111", "1111"].joined(separator: gap)

            XCTAssertEqual(PayabliLogMessage("v=\(LeakingLoggable(text)) end").rendered, "v=[REDACTED] end", gap.unicodeScalars.first!.properties.name ?? gap)
        }
        XCTAssertEqual(PayabliLogMessage("v=\(LeakingLoggable("x4111a1111Z1111q1111y"))").rendered, "v=x4111a1111Z1111q1111y")
    }

    /// A dynamic cast reads conditional conformances too, so `Optional` or `Array` made loggable for `String` fails here.
    func testNoTextTypeIsLoggable() {
        let textTypes: [(name: String, type: Any.Type)] = [
            ("String", String.self),
            ("Substring", Substring.self),
            ("Character", Character.self),
            ("Data", Data.self),
            ("URL", URL.self),
            ("UUID", UUID.self),
            ("String?", String?.self),
            ("[String]", [String].self)
        ]

        for textType in textTypes {
            XCTAssertFalse(textType.type is any PayabliLoggable.Type, "\(textType.name) is loggable")
        }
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

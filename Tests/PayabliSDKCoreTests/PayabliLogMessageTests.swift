import Foundation
@testable import PayabliSDKCore
import XCTest

/// What each kind of value a log record may carry renders as. A `String` has no overload to reach, so a record that
/// interpolates one does not build.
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

    /// A `Decimal` made from a `Double` carries binary digits (0.07 is 0.07000000000000001024), so a record writes every
    /// amount at six places and the digit check does not redact it.
    func testAnAmountMadeFromADoubleIsWrittenAtSixPlaces() {
        let cases: [(Decimal, String)] = [
            (Decimal(0.499), "0.499"), (Decimal(0.07), "0.07"), (Decimal(0.57), "0.57"), (Decimal(3.133), "3.133"),
            (Decimal(string: "0.1234564")!, "0.123456"), (Decimal(string: "0.1234565")!, "0.123457"),
            (Decimal(string: "-0.0000005")!, "-0.000001"), (12, "12")
        ]
        for (amount, written) in cases {
            let message: PayabliLogMessage = "amount=\(amount)"
            XCTAssertEqual(message.rendered, "amount=\(written)")
        }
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
        XCTAssertEqual(LoggedCurrency.allCases.count, PayabliCurrency.allCases.count + 1)
        for currency in PayabliCurrency.allCases {
            XCTAssertEqual(PayabliLogMessage("\(currency.logged)").rendered, table[currency])
        }
        XCTAssertEqual(PayabliLogMessage("\(LoggedCurrency.unexpected)").rendered, "[unexpected]")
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

    func testRecordsAreEqualByTheTextTheyAreWritten() {
        let first: PayabliLogMessage = "pan=\(411_111_111_111_111)"
        let second: PayabliLogMessage = "pan=\(555_555_555_555_444)"

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, "pan=\(41)")
    }

    func testAGenericHelperOverALoggableIsCheckedWithWhatFollowsIt() {
        func described(_ value: some PayabliLoggable) -> PayabliLogMessage {
            "\(value)"
        }

        XCTAssertEqual(PayabliLogMessage("\(described(LeakingLoggable("pan=4111111")))\(11_117_384)").rendered, "pan=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("\([LeakingLoggable("pan=41111111")])\(1111)").rendered, "pan=[REDACTED]")
    }

    /// A message is not a loggable, so neither the list overload nor a generic helper can take its checked text.
    func testAMessageIsNotALoggable() {
        XCTAssertFalse(PayabliLogMessage.self is any PayabliLoggable.Type)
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
            ("Decimal", "a=\(Decimal(string: "4111111111115823")!)", "4111111111115823", "[REDACTED]"),
            ("dashes", "id=\(LeakingLoggable("4111-1111-1111-6290"))", "4111-1111-1111-6290", "[REDACTED]"),
            ("underscores", "id=\(LeakingLoggable("4111_1111_1111_7012"))", "4111_1111_1111_7012", "[REDACTED]"),
            ("dots", "id=\(LeakingLoggable("4111.1111.1111.7135"))", "4111.1111.1111.7135", "[REDACTED]"),
            ("spaces", "id=\(LeakingLoggable("4111 1111 1111 7246"))", "4111 1111 1111 7246", "[REDACTED]"),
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
            ("sdk=\(LeakingLoggable("0.3.0"))", "sdk=0.3.0"),
            ("status=\(200) bytes=\(1234) ms=\(5678)", "status=200 bytes=1234 ms=5678"),
            ("attempt \(3) of \(5)", "attempt 3 of 5"),
            ("id=\(LeakingLoggable("6F9619FF-8B86-D011-B42D-00C04FC964FF"))", "id=6F9619FF-8B86-D011-B42D-00C04FC964FF"),
            ("id=\(LeakingLoggable("E621E1F8-C36C-495A-93FC-0C247A3E6E5F"))", "id=E621E1F8-C36C-495A-93FC-0C247A3E6E5F"),
            ("txn=\(LeakingLoggable("3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"))", "txn=3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"),
            ("id=\(LeakingLoggable("6F9619FF-8B86-1011-1420-00C04FC964FF"))", "id=6F9619FF-8B86-1011-1420-00C04FC964FF"),
            ("txn=\(LeakingLoggable("227-3f9a_b.c"))", "txn=227-3f9a_b.c"),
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
            XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable(uuid))").rendered, "id=\(uuid)")
        }
    }

    /// 13 digits run from right after a dash to the next letter, so the run is not letter-bounded and is replaced.
    func testAUUIDWhoseDigitRunStartsAfterADashIsRedacted() {
        XCTAssertEqual(
            PayabliLogMessage("id=\(LeakingLoggable("1001CDAF-4820-4329-9647-7C846458558B"))").rendered,
            "id=1001CDAF-[REDACTED]C846458558B"
        )
    }

    func testElevenDigitsSurviveAndTwelveDoNot() {
        XCTAssertEqual(PayabliLogMessage("n=\(12_345_678_901)").rendered, "n=12345678901")
        XCTAssertEqual(PayabliLogMessage("n=\(123_456_789_012)").rendered, "n=[REDACTED]")

        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("12345678901"))").rendered, "id=12345678901")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("123456789012"))").rendered, "id=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("1234-5678-901"))").rendered, "id=1234-5678-901")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("1234-5678-9012"))").rendered, "id=[REDACTED]")
    }

    /// A letter ends a run, and a run with a letter directly on both sides needs 12 digits in a row to be refused.
    func testARunWithALetterDirectlyOnBothSidesKeepsUnderTwelveDigitsInARow() {
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("4111a1111b1111c1111"))").rendered, "id=4111a1111b1111c1111")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("x4111-1111-1111-1111y"))").rendered, "id=x4111-1111-1111-1111y")
        XCTAssertEqual(PayabliLogMessage("v=\(LeakingLoggable("x4111-1111-1111-1111y"))").rendered, "v=x4111-1111-1111-1111y")
    }

    /// A split run with an ASCII letter on one side only is not letter-bounded, so 12 digits in all are redacted.
    func testASplitRunWithALetterOnOneSideOnlyIsRedacted() {
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("x4111-1111-1111-1111"))").rendered, "id=x[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("x4111-1111-1111-1111-"))").rendered, "id=x[REDACTED]-")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("4111-1111-1111-1111y"))").rendered, "id=[REDACTED]y")
        XCTAssertEqual(PayabliLogMessage("id=\(LeakingLoggable("-4111-1111-1111-1111y"))").rendered, "id=-[REDACTED]y")
    }

    /// Marks, invisible fillers and dash-like letters outside ASCII are gaps, so they join the groups around them.
    func testOnlyAnAsciiLetterEndsADigitRun() {
        let gaps = [
            "\u{0345}",
            "\u{064B}",
            "\u{05B0}",
            "\u{3164}",
            "\u{115F}",
            "\u{1160}",
            "\u{FFA0}",
            "\u{30FC}",
            "\u{0640}",
            "\u{FF70}",
            "é"
        ]
        for gap in gaps {
            let text = ["4111", "1111", "1111", "1111"].joined(separator: gap)

            XCTAssertEqual(
                PayabliLogMessage("v=\(LeakingLoggable(text)) end").rendered,
                "v=[REDACTED] end",
                gap.unicodeScalars.first!.properties.name ?? gap
            )
        }
        XCTAssertEqual(PayabliLogMessage("v=\(LeakingLoggable("x4111a1111Z1111q1111y"))").rendered, "v=x4111a1111Z1111q1111y")
    }

    /// 12 digits in a row are redacted even with a letter directly on both sides.
    func testTwelveDigitsInARowAreRedactedBetweenLetters() {
        XCTAssertEqual(PayabliLogMessage("ref\(4_111_111_111_111_111)x").rendered, "ref[REDACTED]x")
        XCTAssertEqual(PayabliLogMessage("ref\(41_111_111_111)x").rendered, "ref41111111111x")
    }

    /// A Double is written with 3 decimals, so its digits are counted as written.
    func testADoubleIsCheckedAsWritten() {
        XCTAssertEqual(PayabliLogMessage("v=\(99_999_999.5)").rendered, "v=99999999.500")
        XCTAssertEqual(PayabliLogMessage("v=\(123_456_789.5)").rendered, "v=[REDACTED]")
        XCTAssertEqual(PayabliLogMessage("w\(123_456_789.5)s").rendered, "w123456789.500s")
    }

    /// A Decimal is written at six places with its significant digits, so its digits are counted as written.
    func testADecimalIsCheckedAsWritten() throws {
        let rows: [(text: String, rendered: String)] = [
            ("1000000000.00", "v=1000000000"), ("999999999.99", "v=999999999.99"), ("1000000000.01", "v=[REDACTED]")
        ]
        for row in rows {
            let value = try XCTUnwrap(Decimal(string: row.text, locale: Locale(identifier: "en_US_POSIX")))

            XCTAssertEqual(PayabliLogMessage("v=\(value)").rendered, row.rendered, row.text)
        }
    }

    /// A record printed outside the logger shows its checked text and never the text before the check.
    func testARecordPrintedOutsideTheLoggerShowsOnlyItsCheckedText() {
        let message: PayabliLogMessage = "card \(4_111_111_111_111_111)"
        var dumped = ""
        dump(message, to: &dumped)
        let children = Mirror(reflecting: message).children.map { "\($0.label ?? "_")=\($0.value)" }

        XCTAssertEqual(String(describing: message), "card [REDACTED]")
        XCTAssertEqual(String(reflecting: message), "PayabliLogMessage(\"card [REDACTED]\")")
        XCTAssertEqual(children, ["rendered=card [REDACTED]"])
        for printed in [String(describing: message), String(reflecting: message), dumped] + children {
            XCTAssertFalse(printed.contains("4111"), printed)
        }
        XCTAssertFalse(dumped.contains("unchecked"), dumped)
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

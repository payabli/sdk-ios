import XCTest

/// The six digits the activation sheet's one field holds, however they arrive.
final class ActivationCodeEntryTests: XCTestCase {
    func testOnlyDigitsAreKept() {
        XCTAssertEqual(ActivationCodeEntry("12 3-456").digits, "123456")
    }

    func testLeadingZerosAreKept() {
        XCTAssertEqual(ActivationCodeEntry("000001").digits, "000001")
    }

    func testAPasteLongerThanSixKeepsTheFirstSix() {
        XCTAssertEqual(ActivationCodeEntry("1234567").digits, "123456")
    }

    func testDigitsFromOtherScriptsAreNotKept() {
        XCTAssertEqual(ActivationCodeEntry("١٢٣456").digits, "456")
    }

    func testTheEntryIsCompleteOnlyAtSixDigits() {
        XCTAssertFalse(ActivationCodeEntry("").isComplete)
        XCTAssertFalse(ActivationCodeEntry("12345").isComplete)
        XCTAssertTrue(ActivationCodeEntry("123456").isComplete)
    }

    func testEachBoxShowsItsDigitAndTheRestAreEmpty() {
        let entry = ActivationCodeEntry("012")

        XCTAssertEqual((0 ..< ActivationCodeEntry.length).map(entry.digit(at:)), ["0", "1", "2", nil, nil, nil])
    }

    func testOnlySixDigitsAndNothingElseIsACode() {
        XCTAssertTrue(ActivationCodeEntry.isCode("012345"))
        XCTAssertFalse(ActivationCodeEntry.isCode("12345"))
        XCTAssertFalse(ActivationCodeEntry.isCode("1234567"))
        XCTAssertFalse(ActivationCodeEntry.isCode("12-3456"))
        XCTAssertFalse(ActivationCodeEntry.isCode(" 123456"))
        XCTAssertFalse(ActivationCodeEntry.isCode("١٢٣٤٥٦"))
    }

    func testACodeFromElsewhereIsTakenOnlyAsItStands() {
        XCTAssertEqual(ActivationCodeEntry(exactly: "012345")?.digits, "012345")
        XCTAssertNil(ActivationCodeEntry(exactly: "1234567"))
        XCTAssertNil(ActivationCodeEntry(exactly: "12-3456"))
        XCTAssertNil(ActivationCodeEntry(exactly: " 123456"))
        XCTAssertNil(ActivationCodeEntry(exactly: "12345"))
    }

    func testTheDescriptionNeverCarriesTheDigits() {
        XCTAssertFalse(String(describing: ActivationCodeEntry("987654")).contains("987654"))
    }
}

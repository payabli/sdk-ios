@testable import PayabliSDKCore
import XCTest

/// A payment's correlator is the first 16 bytes of its key's SHA-256 digest, as 22 characters of unpadded base64url.
final class TelemetryPaymentCorrelatorTests: XCTestCase {
    func testAKeyMapsToTheKnownDigest() {
        let correlator = TelemetryPaymentCorrelator(idempotencyKey: "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b")

        XCTAssertEqual(correlator.value, "sD9wxoBu3KEEGFZArKUC6Q")
    }

    func testAnUpperCaseKeyIsHashedInTheCaseItIsSent() {
        // A minted key is a `uuidString`, which is upper case. Lower-cased first it would give `JOIrWuJZ5V3sbIoy8lYCQA`.
        let correlator = TelemetryPaymentCorrelator(idempotencyKey: "ABCDEFAB-0000-4000-8000-000000000001")

        XCTAssertEqual(correlator.value, "vX_skCADic-QnADpau-7VQ")
    }

    func testTheDigestIsWrittenInTheURLAlphabetWithoutPadding() {
        // Standard base64 writes this digest `47DEQpj8HBSa+/TImW+5JA==`.
        XCTAssertEqual(TelemetryPaymentCorrelator(idempotencyKey: "").value, "47DEQpj8HBSa-_TImW-5JA")
    }

    func testTheCorrelatorIsNeitherTheKeyNorHexNorPartOfTheKey() {
        let key = "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b"

        let value = TelemetryPaymentCorrelator(idempotencyKey: key).value

        XCTAssertEqual(value.count, 22)
        XCTAssertTrue(TelemetryCatalog.isPaymentCorrelator(value), value)
        XCTAssertNotEqual(value, key)
        XCTAssertFalse(key.contains(value))
        XCTAssertNotEqual(value, "b03f70c6806edca104185640aca502e9", "the digest's first 16 bytes in hex")
        XCTAssertFalse(value.allSatisfy(\.isHexDigit), value)
    }

    func testTwoKeysMapToTwoCorrelatorsAndOneKeyToOne() {
        XCTAssertEqual(
            TelemetryPaymentCorrelator(idempotencyKey: "k1"),
            TelemetryPaymentCorrelator(idempotencyKey: "k1")
        )
        XCTAssertNotEqual(
            TelemetryPaymentCorrelator(idempotencyKey: "k1"),
            TelemetryPaymentCorrelator(idempotencyKey: "k2")
        )
    }
}

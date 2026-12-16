import Foundation
@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// A transaction id reaches a record only as read from the service's answer, written `paypoint=<digits> txn=<hex>`, and
/// the record's digit check still applies to each part: a run of 12 digits in the hex is written `[REDACTED]`.
@available(iOS 18.0, *)
final class TransactionIdLoggingTests: XCTestCase {
    private static let hex = "3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"

    func testAnIdOfTheMintedShapeIsWrittenAsMinted() throws {
        XCTAssertEqual(try Self.logged("3040-\(Self.hex)"), "paypoint=3040 txn=\(Self.hex)")
        XCTAssertEqual(try Self.logged("1-\(Self.hex)"), "paypoint=1 txn=\(Self.hex)")
        XCTAssertEqual(try Self.logged("1234567890-\(Self.hex)"), "paypoint=1234567890 txn=\(Self.hex)")
    }

    func testLeadingZerosInTheGuidAreKept() throws {
        let guid = "000000000000000000000000000abcde"

        XCTAssertEqual(try Self.logged("3040-\(guid)"), "paypoint=3040 txn=\(guid)")
        XCTAssertEqual(try Self.logged("7-00000000000000000000000000000000"), "paypoint=7 txn=00000000000000000000000000000000")
    }

    func testUppercaseHexIsWrittenLowercase() throws {
        XCTAssertEqual(try Self.logged("3040-\(Self.hex.uppercased())"), "paypoint=3040 txn=\(Self.hex)")
    }

    func testEveryOtherShapeIsWrittenUnexpected() throws {
        let rows = [
            "", "3040-\(Self.hex)\n", "3040 -\(Self.hex)", "3040-\(Self.hex.dropLast())@", "3040--\(Self.hex.dropFirst())",
            "-\(Self.hex)", "٣٠٤٠-\(Self.hex)", "３０４０-\(Self.hex)", "3040-\(Self.hex.dropLast())é",
            "3040-\(Self.hex)0", "3040-\(Self.hex.dropLast())", "12345678901-\(Self.hex)", "3040-3a7f21c9-e0b8-4d5f-9a6e-2c1b7d0f4e38",
            "3040-\(Self.hex.dropLast())g", "3040\(Self.hex)", String(repeating: "1", count: 129), "TXN-LOG-CONTENT"
        ]
        for row in rows {
            XCTAssertEqual(try Self.logged(row), "txn=[unexpected]", row.debugDescription)
        }
    }

    /// A paypoint of any allowed length is written whole beside a hex part with no 12-digit block.
    func testEachPaypointLengthIsKeptBesideItsHex() throws {
        for paypoint in ["7", "3040", "12345678", "1234567890"] {
            let id = try Self.decoded("\(paypoint)-\(Self.hex)")

            XCTAssertEqual(PayabliLogMessage("id \(id)").rendered, "id paypoint=\(paypoint) txn=\(Self.hex)", paypoint)
        }
    }

    /// The hex part goes through the record's digit check: a block of 12 digits in a row is replaced, the paypoint kept.
    func testATwelveDigitBlockInTheHexIsRedactedAndThePaypointKept() throws {
        let tail = String(repeating: "e", count: 16)
        for paypoint in ["7", "1234567890"] {
            let id = try Self.decoded("\(paypoint)-ab123456789012cd\(tail)")

            XCTAssertEqual(PayabliLogMessage("\(id)").rendered, "paypoint=\(paypoint) txn=ab[REDACTED]cd\(tail)", paypoint)
        }
    }

    /// The letters of `txn` end the paypoint's digit run, so the paypoint never joins a run the hex opens with.
    func testThePaypointAndTheHexAreCheckedApart() throws {
        let hexRun = try Self.decoded("3040-12345678ab\(String(repeating: "c", count: 22))")
        let split = try Self.decoded("4111111111-111111\(String(repeating: "a", count: 26))")

        XCTAssertEqual(PayabliLogMessage("\(hexRun)").rendered, "paypoint=3040 txn=12345678ab\(String(repeating: "c", count: 22))")
        XCTAssertEqual(PayabliLogMessage("\(split)").rendered, "paypoint=4111111111 txn=111111\(String(repeating: "a", count: 26))")
    }

    func testTheInitiateAnswerIsLoggedWithItsIdAndCode() async throws {
        let rows: [(id: String, line: String)] = [
            ("3040-\(Self.hex)", "paypoint=3040 txn=\(Self.hex)"),
            (
                "3040-ab123456789012cd\(String(repeating: "e", count: 16))",
                "paypoint=3040 txn=ab[REDACTED]cd\(String(repeating: "e", count: 16))"
            ),
            ("TXN-LOG-CONTENT", "txn=[unexpected]")
        ]
        for row in rows {
            let sink = LogLineSink()
            let body = try JSONSerialization.data(withJSONObject: ["code": "A0000", "data": ["paymentTransId": row.id]])
            let client = TTPTransactionClient(transport: RecordingRouteTransport(answer: .status(200, body: body)), logger: sink.logger)

            let opened = try await client.initiate(
                entryPoint: "e",
                deviceId: "d",
                idempotencyKey: "k",
                paymentDetails: PayabliTTPPaymentDetails(amount: 1)
            )

            XCTAssertEqual(opened.id, row.id)
            XCTAssertTrue(sink.lines.contains("[initiate] ← isApproved=true code=A0000 \(row.line)"), "\(sink.lines)")
        }
    }

    /// A declined opening carries no transaction, and its line says so.
    func testADeclinedInitiateAnswerWithNoDataIsLoggedWithoutAnId() async throws {
        let sink = LogLineSink()
        let body = try JSONSerialization.data(withJSONObject: ["code": "D2001", "reason": "Do not honor"])
        let client = TTPTransactionClient(transport: RecordingRouteTransport(answer: .status(200, body: body)), logger: sink.logger)

        do {
            _ = try await client.initiate(
                entryPoint: "e",
                deviceId: "d",
                idempotencyKey: "k",
                paymentDetails: PayabliTTPPaymentDetails(amount: 1)
            )
            XCTFail("a declined opening returned a payment")
        } catch PayabliTTPError.paymentNotOpened {}

        XCTAssertTrue(sink.lines.contains("[initiate] ← isApproved=false code=D2001 txn=<nil>"), "\(sink.lines)")
    }

    func testTheReadersChargeLineWritesTheIdAsRead() throws {
        let rows: [(id: String, written: String)] = [
            ("3040-\(Self.hex)", "paypoint=3040 txn=\(Self.hex)"),
            (
                "3040-ab123456789012cd\(String(repeating: "e", count: 16))",
                "paypoint=3040 txn=ab[REDACTED]cd\(String(repeating: "e", count: 16))"
            ),
            ("TXN-LOG-CONTENT", "txn=[unexpected]")
        ]
        for row in rows {
            let request = CardReadRequest(
                amount: 1,
                merchantTransactionId: row.id,
                loggedTransactionId: try Self.decoded(row.id)
            )

            XCTAssertEqual(
                FiservCardReader.chargeLine(for: request, currency: .usd).rendered,
                "[fiserv.charges] → amount=1 currency=USD \(row.written)"
            )
        }
        let unread = CardReadRequest(amount: 1, merchantTransactionId: "3040-\(Self.hex)", loggedTransactionId: nil)
        XCTAssertEqual(
            FiservCardReader.chargeLine(for: unread, currency: nil).rendered,
            "[fiserv.charges] → amount=1 currency=<nil> txn=<nil>"
        )
    }

    private struct Holder: Decodable {
        let id: TransactionId
    }

    /// - Parameter text: the id as an answer would carry it.
    /// - Returns: the id as decoded from that answer.
    private static func decoded(_ text: String) throws -> TransactionId {
        try JSONDecoder().decode(Holder.self, from: JSONSerialization.data(withJSONObject: ["id": text])).id
    }

    /// - Parameter text: the id as an answer would carry it.
    /// - Returns: what a record writes for it, before the record's digit check.
    private static func logged(_ text: String) throws -> String {
        try decoded(text).logDescription
    }
}

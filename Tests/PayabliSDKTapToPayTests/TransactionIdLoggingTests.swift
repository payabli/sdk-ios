import Foundation
@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// A transaction id reaches a record only as read from the service's answer, and the record's digit check still applies
/// to it: a run of 12 digits in it is written `[REDACTED]`, the rest of the id as it came.
@available(iOS 18.0, *)
final class TransactionIdLoggingTests: XCTestCase {
    private static let hex = "3a7f21c9e0b84d5f9a6e2c1b7d0f4e38"

    func testAnIdOfTheMintedShapeIsWrittenAsMinted() throws {
        XCTAssertEqual(try Self.logged("3040-\(Self.hex)"), "3040-\(Self.hex)")
        XCTAssertEqual(try Self.logged("1-\(Self.hex)"), "1-\(Self.hex)")
        XCTAssertEqual(try Self.logged("1234567890-\(Self.hex)"), "1234567890-\(Self.hex)")
    }

    func testLeadingZerosInTheGuidAreKept() throws {
        let guid = "000000000000000000000000000abcde"

        XCTAssertEqual(try Self.logged("3040-\(guid)"), "3040-\(guid)")
        XCTAssertEqual(try Self.logged("7-00000000000000000000000000000000"), "7-00000000000000000000000000000000")
    }

    func testUppercaseHexIsWrittenLowercase() throws {
        XCTAssertEqual(try Self.logged("3040-\(Self.hex.uppercased())"), "3040-\(Self.hex)")
    }

    func testEveryOtherShapeIsWrittenUnexpected() throws {
        let rows = [
            "", "3040-\(Self.hex)\n", "3040 -\(Self.hex)", "3040-\(Self.hex.dropLast())@", "3040--\(Self.hex.dropFirst())",
            "-\(Self.hex)", "٣٠٤٠-\(Self.hex)", "３０４０-\(Self.hex)", "3040-\(Self.hex.dropLast())é",
            "3040-\(Self.hex)0", "3040-\(Self.hex.dropLast())", "12345678901-\(Self.hex)", "3040-3a7f21c9-e0b8-4d5f-9a6e-2c1b7d0f4e38",
            "3040-\(Self.hex.dropLast())g", "3040\(Self.hex)", String(repeating: "1", count: 129), "TXN-LOG-CONTENT"
        ]
        for row in rows {
            XCTAssertEqual(try Self.logged(row), "[unexpected]", row.debugDescription)
        }
    }

    /// The id goes through the record's digit check: only the run that holds 12 digits is replaced.
    func testARunOfTwelveDigitsInAnIdIsRedactedAndTheRestKept() throws {
        let headRun = try Self.decoded("3040-12345678ab\(String(repeating: "c", count: 22))")
        let innerBlock = try Self.decoded("3040-ab123456789012cd\(String(repeating: "e", count: 16))")
        let panShaped = try Self.decoded("4111111111-111111\(String(repeating: "a", count: 26))")

        XCTAssertEqual(PayabliLogMessage("id=\(headRun)").rendered, "id=[REDACTED]ab\(String(repeating: "c", count: 22))")
        XCTAssertEqual(PayabliLogMessage("id=\(innerBlock)").rendered, "id=3040-ab[REDACTED]cd\(String(repeating: "e", count: 16))")
        XCTAssertEqual(PayabliLogMessage("id=\(panShaped)").rendered, "id=[REDACTED]\(String(repeating: "a", count: 26))")
        let minted = try Self.decoded("3040-\(Self.hex)")
        XCTAssertEqual(PayabliLogMessage("\(41_111_111_111)\(minted)").rendered, "[REDACTED]\(Self.hex.dropFirst())")
        XCTAssertEqual(PayabliLogMessage("x\(41_111_111_111)\(minted)").rendered, "x[REDACTED]\(Self.hex.dropFirst())")
    }

    /// Recorded by decision: an ASCII letter directly before the id bounds its run, so a PAN-shaped id behind a literal
    /// ending in a letter is written in full. Both sites write `=` before the id.
    func testAnIdBehindALetterIsBoundedByIt() throws {
        let panShaped = try Self.decoded("4111111111-111111\(String(repeating: "a", count: 26))")

        XCTAssertEqual(PayabliLogMessage("txn\(panShaped)").rendered, "txn4111111111-111111\(String(repeating: "a", count: 26))")
    }

    func testTheInitiateAnswerIsLoggedWithItsIdAndCode() async throws {
        let rows: [(id: String, line: String)] = [
            ("3040-\(Self.hex)", "paymentTransId=3040-\(Self.hex)"),
            (
                "3040-ab123456789012cd\(String(repeating: "e", count: 16))",
                "paymentTransId=3040-ab[REDACTED]cd\(String(repeating: "e", count: 16))"
            ),
            ("4111111111-111111\(String(repeating: "a", count: 26))", "paymentTransId=[REDACTED]\(String(repeating: "a", count: 26))")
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

    func testTheReadersChargeLineWritesTheIdAsRead() throws {
        let rows: [(id: String, written: String)] = [
            ("3040-\(Self.hex)", "3040-\(Self.hex)"),
            ("3040-ab123456789012cd\(String(repeating: "e", count: 16))", "3040-ab[REDACTED]cd\(String(repeating: "e", count: 16))"),
            ("TXN-LOG-CONTENT", "[unexpected]")
        ]
        for row in rows {
            let request = CardReadRequest(amount: 1, merchantTransactionId: row.id, loggedTransactionId: try Self.decoded(row.id))

            XCTAssertEqual(
                FiservCardReader.chargeLine(for: request, currency: .usd).rendered,
                "[fiserv.charges] → amount=1 currency=USD merchantTxId=\(row.written)"
            )
        }
        let unread = CardReadRequest(amount: 1, merchantTransactionId: "3040-\(Self.hex)")
        XCTAssertEqual(
            FiservCardReader.chargeLine(for: unread, currency: nil).rendered,
            "[fiserv.charges] → amount=1 currency=<nil> merchantTxId=<nil>"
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

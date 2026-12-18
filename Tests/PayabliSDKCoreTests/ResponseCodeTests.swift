import Foundation
@testable import PayabliSDKCore
import XCTest

/// A response code reaches a record only from the service's answer, read byte by byte into numbers.
final class ResponseCodeTests: XCTestCase {
    func testEachShapeTheServiceSendsIsWrittenAsSent() throws {
        for code in ["D0329", "E9101", "A0001", "A0000", "400", "221", "1", "0", "0425", "9999"] {
            XCTAssertEqual(try Self.logged(code: code), code)
        }
    }

    func testTheLegacyNumericCodeIsWrittenAsItsNumber() throws {
        let body = Data(#"{"code":7}"#.utf8)

        XCTAssertEqual(try JSONDecoder().decode(Holder.self, from: body).code.logDescription, "7")
    }

    func testEveryOtherShapeIsWrittenUnexpected() throws {
        let rows = [
            "", "D0329\n", "D 329", "D@329", "D-329", "-1", "12345", "D03291", "D032", "d0329", "DD0329", " 400",
            "٤٠٠", "４００", "É0001", "4111111111111111", String(repeating: "1", count: 129), "pyb_x"
        ]
        for code in rows {
            XCTAssertEqual(try Self.logged(code: code), "[unexpected]", code.debugDescription)
        }
    }

    /// The service's envelope carries the code twice over: as text for the SDK and as a `ResponseCode` for a record.
    func testTheEnvelopeReadsItsCodeForARecord() throws {
        let body = Data(#"{"code":"D0329","reason":"Invalid amount","data":null}"#.utf8)
        let envelope = try JSONDecoder().decode(PayabliV2Envelope<Empty>.self, from: body)

        XCTAssertEqual(envelope.code, "D0329")
        XCTAssertEqual(PayabliLogMessage("code=\(envelope.loggedCode)").rendered, "code=D0329")
    }

    private struct Holder: Decodable {
        let code: ResponseCode
    }

    private struct Empty: Decodable {}

    /// - Parameter code: the code's text as an answer would carry it.
    /// - Returns: what a record writes for it.
    private static func logged(code: String) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["code": code])
        return try JSONDecoder().decode(Holder.self, from: body).code.logDescription
    }
}

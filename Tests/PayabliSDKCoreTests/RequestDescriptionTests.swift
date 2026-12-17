import Foundation
@testable import PayabliSDKCore
import XCTest

/// A request's headers carry the credential once the chain has run and its body can carry card data, and a response's
/// body and headers can carry the same, so neither may appear in what `String(describing:)`, `String(reflecting:)` or
/// `dump` print.
final class RequestDescriptionTests: XCTestCase {
    func testARequestPrintsItsMethodAndRouteAndNoHeaderBodyOrPath() {
        let request = PayabliRequest(
            method: .post,
            path: "/path-sentinel",
            route: "/api/v2/MoneyIn/void/{transId}",
            query: [URLQueryItem(name: "query", value: "query-sentinel")],
            headers: ["Authorization": "Bearer token-sentinel"],
            body: Data(#"{"cardNumber":"body-sentinel"}"#.utf8)
        )

        XCTAssertEqual(String(describing: request), "PayabliRequest(method: POST, route: /api/v2/MoneyIn/void/{transId})")
        for rendering in Self.renderings(of: request) {
            XCTAssertTrue(rendering.contains("POST"), rendering)
            XCTAssertTrue(rendering.contains("/api/v2/MoneyIn/void/{transId}"), rendering)
            XCTAssertFalse(rendering.contains("sentinel"), rendering)
            XCTAssertFalse(rendering.contains("Authorization"), rendering)
        }
    }

    func testARequestWithoutARouteWritesNone() {
        let request = PayabliRequest(method: .get, path: "/path-sentinel")

        XCTAssertEqual(String(describing: request), "PayabliRequest(method: GET, route: <none>)")
        for rendering in Self.renderings(of: request) {
            XCTAssertTrue(rendering.contains("<none>"), rendering)
            XCTAssertFalse(rendering.contains("sentinel"), rendering)
        }
    }

    func testAResponsePrintsItsStatusAndSizeAndNoHeaderOrBody() {
        let response = PayabliResponse(
            statusCode: 402,
            headers: ["Set-Cookie": "cookie-sentinel"],
            body: Data(#"{"token":"body-sentinel"}"#.utf8)
        )

        for rendering in Self.renderings(of: response) {
            XCTAssertTrue(rendering.contains("402"), rendering)
            XCTAssertFalse(rendering.contains("sentinel"), rendering)
            XCTAssertFalse(rendering.contains("Set-Cookie"), rendering)
        }
    }

    /// The body's bytes, which `dump` would otherwise print one number at a time.
    func testAResponseDumpsNoByteOfItsBody() {
        let response = PayabliResponse(statusCode: 200, headers: [:], body: Data([0xAB, 0xCD]))
        var dumped = ""

        dump(response, to: &dumped)

        XCTAssertFalse(dumped.contains("171"), dumped)
        XCTAssertFalse(dumped.contains("205"), dumped)
    }

    /// - Parameter value: the value to print.
    /// - Returns: what `String(describing:)`, `String(reflecting:)` and `dump` print for it.
    private static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), dumped]
    }
}

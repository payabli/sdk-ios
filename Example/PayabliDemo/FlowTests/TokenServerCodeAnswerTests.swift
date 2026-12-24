import XCTest

/// What the activation sheet does with the token server's answer: a code fills the boxes, anything else is a line.
final class TokenServerCodeAnswerTests: XCTestCase {
    private func answer(_ status: Int, _ json: String) -> TokenServerCodeAnswer {
        TokenServerCodeAnswer(status: status, body: Data(json.utf8))
    }

    func testAnAnswerWithACodeFillsTheBoxesWithItsLeadingZeroKept() {
        let answer = answer(200, #"{"code":"012345","expiresAt":"later","resolvedFrom":"request"}"#)

        XCTAssertEqual(answer, .code("012345"))
        XCTAssertEqual(ActivationCodeEntry(answer.code ?? "").digits, "012345")
    }

    func testARefusalIsTheStatusAndTheServersDetailAndFillsNothing() {
        let answer = answer(404, #"{"error":"Local token server failed","detail":"No pending Tap to Pay devices on e1."}"#)

        XCTAssertEqual(answer, .noCode("HTTP 404: No pending Tap to Pay devices on e1."))
        XCTAssertNil(answer.code)
    }

    func testASuccessWithAnEmptyCodeIsNoCode() {
        XCTAssertEqual(answer(200, #"{"code":""}"#), .noCode("HTTP 200"))
    }

    func testASuccessWithANumericCodeIsNoCode() {
        XCTAssertEqual(answer(200, #"{"code":12345}"#), .noCode("HTTP 200"))
    }

    func testAnotherSuccessStatusWithACodeIsTheCode() {
        XCTAssertEqual(answer(201, #"{"code":"654321"}"#), .code("654321"))
    }

    func testNoStatusIsNoCodeEvenWithACodeInTheBody() {
        XCTAssertEqual(answer(0, #"{"code":"654321"}"#), .noCode("HTTP 0"))
    }

    func testARefusalWithNoDetailNamesTheError() {
        XCTAssertEqual(answer(403, #"{"error":"Origin not allowed"}"#), .noCode("HTTP 403: Origin not allowed"))
    }

    func testABodyThatIsNotJSONIsTheStatusAlone() {
        XCTAssertEqual(answer(502, "Bad Gateway"), .noCode("HTTP 502"))
    }

    func testTheDescriptionNeverCarriesTheCode() {
        XCTAssertFalse(String(describing: answer(200, #"{"code":"012345"}"#)).contains("012345"))
    }
}

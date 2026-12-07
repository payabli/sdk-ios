import Foundation
@testable import PayabliSDKCore
import XCTest

/// What each kind of value a log record may carry renders as. A `String` that is not passed as `safe:` has no
/// overload to reach, so its refusal is a build failure rather than a case here.
final class PayabliLogMessageTests: XCTestCase {
    func testALiteralIsTakenAsWritten() {
        let message: PayabliLogMessage = "session_state state=ready"

        XCTAssertEqual(message.rendered, "session_state state=ready")
    }

    func testNumbersAndFlagsRenderAsTheirValues() {
        let count = 3
        let missing: Int? = nil
        let wait = 1.5
        let amount = Decimal(string: "12.34")!
        let approved = true

        let message: PayabliLogMessage = "c=\(count) m=\(missing) w=\(wait) a=\(amount) ok=\(approved)"

        XCTAssertEqual(message.rendered, "c=3 m=nil w=1.5 a=12.34 ok=true")
    }

    func testEachCoreVocabularyRendersItsOwnName() {
        let message: PayabliLogMessage = "\(HTTPMethod.patch) \(PayabliErrorType.networkError) \(SdkState.reinitializeRequired)"

        XCTAssertEqual(message.rendered, "PATCH NETWORK_ERROR reinitialize_required")
    }

    func testASafeStringRendersVerbatim() {
        let route = "/api/v2/MoneyIn/update/{transId}"

        let message: PayabliLogMessage = "→ \(safe: route)"

        XCTAssertEqual(message.rendered, "→ /api/v2/MoneyIn/update/{transId}")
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

    func testTheLoggerHandsTheSinkTheRenderedText() {
        let sink = RecordingLogSink()

        PayabliLogger(category: .network, sink: sink).warning("refused status=\(429)")

        XCTAssertEqual(sink.records.map(\.message), ["refused status=429"])
    }
}

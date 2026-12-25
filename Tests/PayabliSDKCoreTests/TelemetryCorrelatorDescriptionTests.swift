@testable import PayabliSDKCore
import XCTest

/// A payment's correlator groups its attempts' events, so no type holding one prints it where a description reaches:
/// an assertion failure, a crash report, `dump` or `po`.
final class TelemetryCorrelatorDescriptionTests: XCTestCase {
    private static let key = "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b"
    private static let correlator = TelemetryPaymentCorrelator(idempotencyKey: key)

    func testACorrelatorPrintsNeitherItsValueNorItsKey() {
        for rendering in Self.renderings(of: Self.correlator) {
            XCTAssertTrue(rendering.contains("TelemetryPaymentCorrelator"), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
            XCTAssertFalse(rendering.contains(Self.key), rendering)
        }
    }

    func testAnEventPrintsItsNameAndNotItsCorrelator() {
        let event = Self.event(paymentCorrelator: Self.correlator.value)

        for rendering in Self.renderings(of: event) {
            XCTAssertTrue(rendering.contains(TelemetryEventName.payinCaptureCompleted), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
        }
    }

    func testAWireBodyAndItsBatchPrintTheEventsNameAndNotItsCorrelator() {
        let body = TelemetryEventBody(
            Self.event(paymentCorrelator: Self.correlator.value),
            facts: TelemetryDeviceFacts(deviceType: nil, deviceOs: "Ios", osVersion: nil, modelName: nil, packageName: nil)
        )
        XCTAssertEqual(body.paymentCorrelator, Self.correlator.value, "the body carries the correlator it must hide")

        for rendering in Self.renderings(of: body) + Self.renderings(of: TelemetryBatchBody(entry: "entry", events: [body])) {
            XCTAssertTrue(rendering.contains(TelemetryEventName.payinCaptureCompleted), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
        }
    }

    private static func event(paymentCorrelator: String?) -> TelemetryEvent {
        TelemetryEvent(
            sdkVersion: "0.1.0",
            sessionId: "session",
            deviceIdHash: nil,
            entry: "entry",
            environment: "sandbox",
            event: TelemetryEventName.payinCaptureCompleted,
            properties: ["attempt": "1"],
            paymentCorrelator: paymentCorrelator
        )
    }

    /// What `String(describing:)`, string interpolation, `String(reflecting:)` and `dump` print for `value`.
    private static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped]
    }
}

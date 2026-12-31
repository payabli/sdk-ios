@testable import PayabliSDKCore
import XCTest

/// A payment's correlator groups its attempts' events, so no type holding one prints it where a description reaches:
/// an assertion failure, a crash report, `dump` or `po`.
final class TelemetryCorrelatorDescriptionTests: XCTestCase {
    private static let key = "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b"
    private static let correlator = TelemetryPaymentCorrelator(idempotencyKey: key)
    private static let reason = "Declined at sentinel-6612"

    func testACorrelatorPrintsNeitherItsValueNorItsKey() {
        for rendering in Self.renderings(of: Self.correlator) {
            XCTAssertTrue(rendering.contains("TelemetryPaymentCorrelator"), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
            XCTAssertFalse(rendering.contains(Self.key), rendering)
        }
    }

    func testAnEventPrintsItsNameAndNotItsCorrelator() {
        let event = Self.event(idempotencyKeyHash: Self.correlator.value)

        for rendering in Self.renderings(of: event) {
            XCTAssertTrue(rendering.contains(TelemetryEventName.payinCaptureCompleted), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
        }
    }

    func testAnEventAndItsWireBodyPrintTheirPropertiesKeysAndNotTheirValues() {
        let event = Self.event(idempotencyKeyHash: Self.correlator.value, properties: ["attempt": "1", "reason": Self.reason])
        let body = TelemetryEventBody(
            event,
            facts: TelemetryDeviceFacts(deviceType: nil, deviceOs: "Ios", osVersion: nil, modelName: nil, packageName: nil)
        )

        XCTAssertEqual(
            String(describing: event),
            "TelemetryEvent(event: payin.capture.completed, properties: [attempt, reason], idempotencyKeyHash: <redacted>)"
        )
        XCTAssertEqual(
            String(describing: body),
            "TelemetryEventBody(event: payin.capture.completed, properties: [attempt, reason], idempotencyKeyHash: <redacted>)"
        )
        for rendering in Self.renderings(of: event) + Self.renderings(of: body) {
            XCTAssertTrue(rendering.contains("reason"), rendering)
            XCTAssertFalse(rendering.contains(Self.reason), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
        }
    }

    func testAWireBodyAndItsBatchPrintTheEventsNameAndNotItsCorrelator() {
        let body = TelemetryEventBody(
            Self.event(idempotencyKeyHash: Self.correlator.value),
            facts: TelemetryDeviceFacts(deviceType: nil, deviceOs: "Ios", osVersion: nil, modelName: nil, packageName: nil)
        )
        XCTAssertEqual(body.idempotencyKeyHash, Self.correlator.value, "the body carries the correlator it must hide")

        for rendering in Self.renderings(of: body) + Self.renderings(of: TelemetryBatchBody(entry: "entry", events: [body])) {
            XCTAssertTrue(rendering.contains(TelemetryEventName.payinCaptureCompleted), rendering)
            XCTAssertFalse(rendering.contains(Self.correlator.value), rendering)
        }
    }

    private static func event(idempotencyKeyHash: String?, properties: [String: String] = ["attempt": "1"]) -> TelemetryEvent {
        TelemetryEvent(
            sdkVersion: "0.1.0",
            sessionId: "session",
            deviceIdHash: nil,
            entry: "entry",
            environment: "sandbox",
            event: TelemetryEventName.payinCaptureCompleted,
            properties: properties,
            idempotencyKeyHash: idempotencyKeyHash
        )
    }

    /// What `String(describing:)`, string interpolation, `String(reflecting:)` and `dump` print for `value`.
    private static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped]
    }
}

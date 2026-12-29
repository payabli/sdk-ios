@testable import PayabliSDKCore
import XCTest

final class TelemetryCatalogTests: XCTestCase {
    func testEveryKeyIsOneTheServiceAccepts() throws {
        let shape = try NSRegularExpression(pattern: "^[a-z][a-z0-9_]{0,31}$")
        for property in TelemetryProperty.allCases {
            let key = property.rawValue
            let range = NSRange(key.startIndex..., in: key)
            XCTAssertNotNil(shape.firstMatch(in: key, range: range), "\(key) is not snake_case within 32 characters")
        }
    }

    func testEveryEventNameIsOneTheServiceAccepts() throws {
        let shape = try NSRegularExpression(pattern: "^[a-z][A-Za-z0-9]*(\\.[A-Za-z][A-Za-z0-9]*){1,3}$")
        for name in TelemetryCatalog.events.keys {
            let range = NSRange(name.startIndex..., in: name)
            XCTAssertNotNil(shape.firstMatch(in: name, range: range), "\(name) would be dropped by the service")
            XCTAssertLessThanOrEqual(name.count, 64, name)
        }
    }

    func testTheRetiredEventsAreNotInTheCatalog() {
        for retired in ["ttp.attestation.quotaExhausted", "sdk.initialize.started"] {
            XCTAssertNil(TelemetryCatalog.events[retired], retired)
            XCTAssertNil(TelemetryCatalog.scrub(retired, [:]), "\(retired) is dropped whole")
        }
    }

    func testNoEventDeclaresMoreKeysThanOneEventMayCarry() {
        for (name, keys) in TelemetryCatalog.events {
            XCTAssertLessThanOrEqual(keys.count, TelemetryCatalog.maxProperties, name)
        }
    }

    func testAKeyLongerThan64CharactersIsDroppedWithItsValue() {
        let long = String(repeating: "k", count: 65)
        let edge = String(repeating: "e", count: 64)

        let kept = TelemetryCatalog.reduce([long: "1", edge: "2", "outcome": "approved"], to: [long, edge, "outcome"])

        XCTAssertEqual(kept, [edge: "2", "outcome": "approved"])
    }

    func testPairsPastTheTwentiethAreDroppedAndTheEventKeepsTwenty() {
        let keys = (1 ... 25).map { "key_\($0)" }
        let properties = Dictionary(uniqueKeysWithValues: keys.map { ($0, "v") })

        let kept = TelemetryCatalog.reduce(properties, to: Set(keys))

        XCTAssertEqual(kept.count, 20)
        XCTAssertEqual(kept, TelemetryCatalog.reduce(properties, to: Set(keys)), "the same twenty every time")
    }

    func testTheOverflowEventKeepsItsCount() {
        XCTAssertEqual(
            TelemetryCatalog.scrub(TelemetryEventName.sdkTelemetryOverflow, ["dropped": "37"]),
            ["dropped": "37"]
        )
    }

    func testASubmittedFormKeepsItsStepAndNothingElse() {
        XCTAssertEqual(
            TelemetryCatalog.scrub("form.submitted", ["step": "capture", "field": "card_number"]),
            ["step": "capture"]
        )
    }

    func testAPaymentCompletionKeepsItsAttemptAndNoOtherPayInEventDoes() {
        for name in [
            TelemetryEventName.payinCaptureCompleted,
            TelemetryEventName.payinAuthorizeCompleted,
            TelemetryEventName.payinVoidCompleted
        ] {
            XCTAssertEqual(TelemetryCatalog.scrub(name, ["attempt": "2"])?["attempt"], "2", name)
        }
        for name in [TelemetryEventName.payinStoreMethodCompleted, TelemetryEventName.payinReadCompleted] {
            XCTAssertNil(TelemetryCatalog.scrub(name, ["attempt": "2"])?["attempt"], name)
        }
    }

    func testOnlyAPaymentCompletionKeepsACorrelator() {
        let correlated: Set = [
            TelemetryEventName.payinCaptureCompleted,
            TelemetryEventName.payinAuthorizeCompleted,
            TelemetryEventName.payinVoidCompleted
        ]
        let value = "sD9wxoBu3KEEGFZArKUC6Q"

        for name in TelemetryCatalog.events.keys {
            let kept = TelemetryCatalog.idempotencyKeyHash(name, value)
            XCTAssertEqual(kept, correlated.contains(name) ? value : nil, name)
        }
        XCTAssertNil(TelemetryCatalog.idempotencyKeyHash("payin.unknown.completed", value), "an unnamed event")
        XCTAssertNil(TelemetryCatalog.idempotencyKeyHash(TelemetryEventName.payinCaptureCompleted, nil))
    }

    func testACorrelatorOfAnyOtherShapeIsDropped() {
        let refused = [
            "",
            "sD9wxoBu3KEEGFZArKUC6",
            "sD9wxoBu3KEEGFZArKUC6Qx",
            "sD9wxoBu3KEEGFZArKUC6Q==",
            "47DEQpj8HBSa+/TImW+5JA",
            "47DEQpj8HBSa+/TImW+5JA==",
            "b03f70c6806edca104185640aca502e9",
            "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b",
            "sD9wxoBu3KEEGFZArKUC6 ",
            "sD9wxoBu3KEEGFZArKUC6\n",
            "sD9wxoBu3KEEGFZArKUC6.",
            "sD9wxoBu3KEEGFZArKUC6\u{00E9}",
            "sD9wxoBu3KEEGFZArKUC6\u{FF21}",
            // Twenty-two characters with one from the padded or the standard alphabet.
            "sD9wxoBu3KEEGFZArKUC6=",
            "sD9wxoBu3KEEGFZArKUC6+",
            "sD9wxoBu3KEEGFZArKUC6/"
        ]

        for value in refused {
            XCTAssertNil(TelemetryCatalog.idempotencyKeyHash(TelemetryEventName.payinCaptureCompleted, value), value)
        }
        XCTAssertNotNil(TelemetryCatalog.idempotencyKeyHash(TelemetryEventName.payinCaptureCompleted, "47DEQpj8HBSa-_TImW-5JA"))
    }
}

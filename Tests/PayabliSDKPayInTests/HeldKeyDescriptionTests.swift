@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// The types that hold a payment's idempotency key, its correlator, the identifier its key is held under or what the
/// payment describes print none of them where a description reaches: an assertion failure, a crash report, `dump`.
final class HeldKeyDescriptionTests: XCTestCase {
    private static let key = "3f2a1c4e-0b6d-4e8f-9a1b-2c3d4e5f6a7b"
    private static let correlator = TelemetryPaymentCorrelator(idempotencyKey: key)
    private static let transId = "trans-sentinel-77"
    private static let reference = "reference-sentinel-55"
    private static let orderId = "order-sentinel-33"

    func testAReservationPrintsItsAttemptAndNotItsKeyOrTransaction() throws {
        var keys = HeldIdempotencyKeys()
        let reservation = try keys.reserve(
            scope: .void(transId: Self.transId), claimsHeld: true, now: .now, mint: { Self.key }
        )
        XCTAssertEqual(reservation.key, Self.key, "the reservation holds the key it must hide")

        for rendering in Self.renderings(of: reservation) {
            XCTAssertTrue(rendering.contains("attempt"), rendering)
            assertHidesTheKey(rendering)
        }
    }

    func testARecordPrintsItsCountsAndNotItsKey() {
        let record = HeldIdempotencyKeys.Record(
            key: Self.key, reservedAt: .now, payment: nil, sending: true, carried: false, reservations: 2
        )

        for rendering in Self.renderings(of: record) {
            XCTAssertTrue(rendering.contains("reservations"), rendering)
            assertHidesTheKey(rendering)
        }
    }

    func testTheHeldKeysPrintHowManyAndNotWhichKeyOrTransaction() throws {
        var keys = HeldIdempotencyKeys()
        let reservation = try keys.reserve(
            scope: .void(transId: Self.transId), claimsHeld: true, now: .now, mint: { Self.key }
        )
        keys.settle(reservation, outcome: .unknown)
        XCTAssertFalse(keys.isIdle, "the table holds the key it must hide")

        for rendering in Self.renderings(of: keys) {
            XCTAssertTrue(rendering.contains("records"), rendering)
            assertHidesTheKey(rendering)
            // Nor which route holds a payment: the scope's own description names it.
            XCTAssertFalse(rendering.contains("HeldKeyScope"), rendering)
        }
        XCTAssertEqual(String(describing: keys), "HeldIdempotencyKeys(records: 1)")
    }

    func testAReservedAttemptPrintsItsNumberAndNotItsCorrelator() {
        let reserved = PayInAttemptRecord.Reserved(attempt: 2, correlator: Self.correlator)

        // The correlator's own type hides its value, so the member is checked by name as well.
        XCTAssertEqual(String(describing: reserved), "Reserved(attempt: 2)")
        for rendering in Self.renderings(of: reserved) {
            XCTAssertFalse(rendering.contains("correlator"), rendering)
            assertHidesTheKey(rendering)
        }
    }

    func testAnAttemptRecordPrintsItsAttemptAndNotItsCorrelator() {
        let record = PayInAttemptRecord()
        record.take(PayInAttemptRecord.Reserved(attempt: 3, correlator: Self.correlator))

        XCTAssertEqual(String(describing: record), "PayInAttemptRecord(refused: false, attempt: 3)")
        // The reserved attempt's own type hides its correlator, so the record's mirror is checked by its members too.
        XCTAssertEqual(Mirror(reflecting: record).children.map(\.label), ["refused", "attempt"])
        var dumped = ""
        dump(record, to: &dumped)
        XCTAssertFalse(dumped.contains("taken"), dumped)
        XCTAssertFalse(dumped.contains("lock"), dumped)
        for rendering in Self.renderings(of: record) {
            XCTAssertFalse(rendering.contains("correlator"), rendering)
            assertHidesTheKey(rendering)
        }
    }

    func testAScopePrintsItsRouteAndNotTheReferenceOrTransactionItNames() {
        let scopes: [HeldKeyScope] = [
            .capture(reference: Self.reference),
            .authorize(reference: Self.reference),
            .captureAuthorized(transId: Self.transId),
            .void(transId: Self.transId)
        ]

        for scope in scopes {
            XCTAssertTrue(String(describing: scope).hasPrefix("HeldKeyScope."), String(describing: scope))
            for rendering in Self.renderings(of: scope) {
                XCTAssertFalse(rendering.contains(Self.reference), rendering)
                assertHidesTheKey(rendering)
            }
        }
    }

    func testAHeldPaymentDescriptionPrintsNoneOfThePaymentsFields() {
        let payment = HeldPaymentDescription(PayabliPayInRequest(
            paymentMethod: .cash,
            options: PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 4321.98),
                orderId: Self.orderId
            )
        ))

        for rendering in Self.renderings(of: payment) {
            XCTAssertTrue(rendering.contains("HeldPaymentDescription"), rendering)
            XCTAssertFalse(rendering.contains(Self.orderId), rendering)
            XCTAssertFalse(rendering.contains("4321"), rendering)
        }
    }

    private func assertHidesTheKey(_ rendering: String, line: UInt = #line) {
        XCTAssertFalse(rendering.contains(Self.key), rendering, line: line)
        XCTAssertFalse(rendering.contains(Self.correlator.value), rendering, line: line)
        XCTAssertFalse(rendering.contains(Self.transId), rendering, line: line)
    }

    /// What `String(describing:)`, string interpolation, `String(reflecting:)` and `dump` print for `value`.
    private static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped]
    }
}

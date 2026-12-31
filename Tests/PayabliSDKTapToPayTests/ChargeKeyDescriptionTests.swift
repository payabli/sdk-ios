import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// The types that hold a charge's idempotency key, its transaction or what the charge describes print none of them
/// where a description reaches: an assertion failure, a crash report, `dump`.
final class ChargeKeyDescriptionTests: XCTestCase {
    private static let key = "5b7e2d1a-9c4f-4a3e-8b2d-1f0e9d8c7b6a"
    private static let transId = "trans-sentinel-91"
    private static let invoice = "invoice-sentinel-42"
    private static let entry = "entry-sentinel-17"

    func testAReservationPrintsWhetherItWasReusedAndNotItsKey() throws {
        let store = ChargeKeyStore(newKey: { Self.key })
        let reservation = try store.reserve(
            entry: Self.entry, environment: .sandbox, attempt: .newPayment, description: Self.payment()
        )
        XCTAssertEqual(reservation.key, Self.key, "the reservation holds the key it must hide")

        for rendering in Self.renderings(of: reservation) {
            XCTAssertTrue(rendering.contains("reused"), rendering)
            assertHidesEverySentinel(rendering)
        }
    }

    func testAStoreHoldingAChargePrintsNeitherItsKeyNorItsEntryPointNorItsPayment() throws {
        let store = ChargeKeyStore(newKey: { Self.key })
        _ = try store.reserve(entry: Self.entry, environment: .sandbox, attempt: .newPayment, description: Self.payment())

        var dumped = ""
        dump(store, to: &dumped)
        XCTAssertTrue(dumped.contains("underWay"), "the dump reached the held charge: \(dumped)")
        assertHidesEverySentinel(dumped)
    }

    func testAChargeDescriptionPrintsNoneOfTheChargesFields() {
        for rendering in Self.renderings(of: Self.payment()) {
            XCTAssertTrue(rendering.contains("ChargeDescription"), rendering)
            assertHidesEverySentinel(rendering)
        }
    }

    func testAHeldPaymentPrintsItsOutcomeAndNotItsTransactionOrKey() {
        let payment = HeldPayment(paymentTransId: Self.transId, outcome: .indeterminate, key: Self.key, resentKey: true)

        for rendering in Self.renderings(of: payment) {
            XCTAssertTrue(rendering.contains("resentKey"), rendering)
            assertHidesEverySentinel(rendering)
        }
    }

    @MainActor
    func testAChargesProgressPrintsNotItsTransaction() {
        let progress = ChargeProgress()
        progress.paymentTransId = Self.transId

        for rendering in Self.renderings(of: progress) {
            XCTAssertTrue(rendering.contains("ChargeProgress"), rendering)
            assertHidesEverySentinel(rendering)
        }
    }

    /// The description is pinned on its own: with only the mirror kept, a class prints its qualified type name, which
    /// the test above also accepts.
    @MainActor
    func testAChargesProgressDescribesItselfAsRedacted() {
        let progress = ChargeProgress()
        progress.paymentTransId = Self.transId

        XCTAssertEqual(String(describing: progress), "ChargeProgress(redacted)")
        XCTAssertEqual("\(progress)", "ChargeProgress(redacted)")
    }

    private func assertHidesEverySentinel(_ rendering: String, line: UInt = #line) {
        for sentinel in [Self.key, Self.transId, Self.invoice, Self.entry, "8765"] {
            XCTAssertFalse(rendering.contains(sentinel), rendering, line: line)
        }
    }

    private static func payment() -> ChargeDescription {
        ChargeDescription(
            paymentDetails: PayabliTTPPaymentDetails(amount: Decimal(string: "8765.43")!, serviceFee: 0, currency: nil),
            invoice: PayabliTTPInvoiceData(invoiceNumber: invoice)
        )
    }

    /// What `String(describing:)`, string interpolation, `String(reflecting:)` and `dump` print for `value`.
    private static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped]
    }
}

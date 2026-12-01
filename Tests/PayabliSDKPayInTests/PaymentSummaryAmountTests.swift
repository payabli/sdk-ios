import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

final class PaymentSummaryAmountTests: XCTestCase {
    private func details(
        _ totalAmount: Double,
        fee: Double? = nil,
        surcharge: Double? = nil
    ) -> PayabliPayInPaymentDetails {
        PayabliPayInPaymentDetails(totalAmount: totalAmount, serviceFee: fee, surchargeFee: surcharge, currency: .usd)
    }

    private func amount(_ text: String) -> Decimal {
        Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? .nan
    }

    // MARK: - Which rows have a figure

    func testEachFeeFieldReadsItsOwnFigure() {
        let fee = details(12.34, fee: 0.5)
        let surcharge = details(12.34, surcharge: 0.31)

        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: fee), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .surchargeFee, paymentDetails: surcharge), amount("0.31"))
    }

    func testAnAbsentOrZeroFigureHasNoRow() {
        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: details(12.34)))
        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: details(12.34, fee: 0)))
        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: nil))
        XCTAssertNil(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: nil))
    }

    func testAFigureSentAsZeroHasNoRow() {
        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: details(12.34, fee: 0.001)))
    }

    func testAFigureThatCannotBeSentHasNoRowRatherThanFailing() {
        for unsendable in [Double.infinity, -Double.infinity, .nan, 1e30, .greatestFiniteMagnitude] {
            XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: details(12.34, fee: unsendable)))
            XCTAssertNil(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: details(unsendable)))
        }
    }

    // MARK: - A figure that cannot be sent empties every reader

    private let unsendable = 1e40

    func testTheFeeIsEmptyWhenAnotherFigureCannotBeSent() {
        let surcharged = details(12.34, fee: 0.5, surcharge: unsendable)

        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: surcharged))
    }

    func testTheSurchargeIsEmptyWhenAnotherFigureCannotBeSent() {
        let charged = details(unsendable, fee: 0.5, surcharge: 0.31)

        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .surchargeFee, paymentDetails: charged))
    }

    func testTheTotalIsEmptyWhenTheSurchargeCannotBeSent() {
        XCTAssertNil(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: details(12.34, surcharge: unsendable)))
    }

    // MARK: - A payment submit refuses empties every reader

    private func assertEveryFigureIsEmpty(
        _ paymentDetails: PayabliPayInPaymentDetails,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for field in [PayabliPayInField.serviceFee, .surchargeFee] {
            XCTAssertNil(
                PayabliPayInSummaryRows.rowAmount(for: field, paymentDetails: paymentDetails),
                "\(field)",
                file: file,
                line: line
            )
        }
        XCTAssertNil(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: paymentDetails), file: file, line: line)
    }

    func testANegativeServiceFeeEmptiesEveryFigure() {
        assertEveryFigureIsEmpty(details(12.34, fee: -0.5, surcharge: 0.31))
    }

    func testATotalOfZeroOrLessEmptiesEveryFigure() {
        assertEveryFigureIsEmpty(details(-5, fee: 0.5, surcharge: 1))
        assertEveryFigureIsEmpty(details(0, fee: 0.5, surcharge: 1))
    }

    func testATotalSentAsZeroEmptiesEveryFigure() {
        assertEveryFigureIsEmpty(details(0.001, fee: 0.5, surcharge: 0.31))
    }

    func testANegativeSurchargeEmptiesEveryFigure() {
        assertEveryFigureIsEmpty(details(12.34, surcharge: -0.31))
    }

    func testAFieldThatIsNotAnAmountHasNoFigure() {
        XCTAssertNil(PayabliPayInSummaryRows.rowAmount(for: .cardNumber, paymentDetails: details(12.34, fee: 0.5)))
    }

    // MARK: - The figures as supplied

    func testTheAmountFieldHasNoFigureForAnyDetails() {
        let cases: [PayabliPayInPaymentDetails?] = [
            nil,
            details(12.34),
            details(12.34, fee: 0.5),
            details(10.30, surcharge: 0.30),
            details(10.80, fee: 0.5, surcharge: 0.30),
            details(1, fee: 0.5, surcharge: 0.5)
        ]
        for paymentDetails in cases {
            XCTAssertNil(
                PayabliPayInSummaryRows.rowAmount(for: .amount, paymentDetails: paymentDetails),
                "\(String(describing: paymentDetails))"
            )
        }
    }

    func testBesideAFeeTheFeeAndTheTotalAreTheFiguresSupplied() {
        let fee = details(12.34, fee: 0.5)

        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: fee), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: fee), amount("12.34"))
    }

    func testBesideASurchargeTheSurchargeAndTheTotalAreTheFiguresSupplied() {
        let surcharged = details(10.30, surcharge: 0.30)

        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .surchargeFee, paymentDetails: surcharged), amount("0.3"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: surcharged), amount("10.3"))
    }

    func testFeesThatReachTheTotalKeepTheirFigures() {
        let surchargeOverTotal = details(0.30, surcharge: 0.50)
        let feeAtTotal = details(0.5, fee: 0.5)
        let bothAtTotal = details(1, fee: 0.5, surcharge: 0.5)

        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .surchargeFee, paymentDetails: surchargeOverTotal), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: surchargeOverTotal), amount("0.3"))
        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: feeAtTotal), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: feeAtTotal), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .serviceFee, paymentDetails: bothAtTotal), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.rowAmount(for: .surchargeFee, paymentDetails: bothAtTotal), amount("0.5"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: bothAtTotal), amount("1"))
    }

    func testAChargeSentAsZeroHasNoTotalEvenBesideASurcharge() {
        XCTAssertNil(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: details(0.001, surcharge: 0.5)))
    }

    func testAFigureIsReadAtTheTwoPlacesItIsSent() {
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: details(12.345)), amount("12.35"))
        XCTAssertEqual(PayabliPayInSummaryRows.totalRowAmount(paymentDetails: details(0.1)), amount("0.1"))
    }

    // MARK: - Formatting

    private func formatted(_ text: String, _ currency: PayabliCurrency?, _ locale: String) -> String {
        PayabliPayInSummaryRows.formattedAmount(
            amount(text),
            currency: currency,
            locale: Locale(identifier: locale)
        )
    }

    func testTheTextIsTheFigureSentAtTwoPlaces() {
        XCTAssertEqual(formatted("12.345", .usd, "en_US"), "$12.35")
        XCTAssertEqual(formatted("1234.5", .usd, "en_US"), "$1,234.50")
    }

    func testTheDeviceLocaleWritesTheSeparatorsAndTheCurrencyGivesTheSymbol() {
        XCTAssertEqual(formatted("1234.56", .usd, "de_DE"), "1.234,56\u{00A0}$")
    }

    func testAnOmittedCurrencyIsDrawnAsTheUSDItIsSentIn() {
        XCTAssertEqual(formatted("12.34", nil, "en_US"), "$12.34")
        XCTAssertEqual(formatted("1234.56", nil, "de_DE"), "1.234,56\u{00A0}$")
    }

    func testANegativeFigureIsWrittenWithItsSign() {
        XCTAssertEqual(formatted("-0.31", .usd, "en_US"), "-$0.31")
    }
}

@testable import PayabliSDKPayIn
import XCTest

/// A request meets `String(describing:)` in assertion failures and diagnostic output, so the request
/// family's descriptions print kinds and flags: every value a payer entered stays out, on the two
/// requests a host builds and on each type they carry. A stored method's identifiers stay out of every route.
final class PayabliPayInRequestDescriptionTests: XCTestCase {
    func testDescribingACardStoreRequestExposesNoneOfItsValues() {
        let request = PayabliPayInStoreRequest(
            instrument: .card(Self.enteredCard),
            options: PayabliPayInStoreOptions(
                customerData: Self.payer,
                methodDescription: Self.methodDescription
            )
        )

        let description = String(describing: request)

        for value in Self.cardValues + Self.payerValues + [Self.methodDescription] {
            XCTAssertFalse(
                description.contains(value),
                "the description carries \"\(value)\""
            )
        }
        XCTAssertTrue(description.contains("PayabliPayInStoreRequest(instrument: PayabliPayInMethodInput.card"))
    }

    func testDescribingABankStoreRequestExposesNoneOfItsValues() {
        let request = PayabliPayInStoreRequest(
            instrument: .bankAccount(Self.enteredBankAccount),
            options: PayabliPayInStoreOptions(
                customerData: Self.payer,
                methodDescription: Self.methodDescription
            )
        )

        let description = String(describing: request)

        for value in Self.bankValues + Self.payerValues + [Self.methodDescription] {
            XCTAssertFalse(
                description.contains(value),
                "the description carries \"\(value)\""
            )
        }
        XCTAssertTrue(description.contains("PayabliPayInStoreRequest(instrument: PayabliPayInMethodInput.bankAccount"))
    }

    func testDescribingAChargeRequestExposesNoneOfItsValues() {
        let request = PayabliPayInRequest(
            paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: Self.enteredCard, initiator: "payor")),
            options: PayabliPayInRequestConfiguration(
                paymentDetails: Self.details,
                customerData: Self.payer,
                orderDescription: Self.methodDescription
            )
        )

        let description = String(describing: request)

        for value in Self.cardValues + Self.payerValues + Self.detailsValues + [Self.methodDescription] {
            XCTAssertFalse(
                description.contains(value),
                "the description carries \"\(value)\""
            )
        }
        XCTAssertTrue(description.contains("PayabliPayInRequest(paymentMethod: PayabliPayInPaymentMethod.card"))
    }

    func testReflectingAStoreRequestExposesNoneOfItsValues() {
        let request = PayabliPayInStoreRequest(
            instrument: .card(Self.enteredCard),
            options: PayabliPayInStoreOptions(customerData: Self.payer)
        )

        let reflection = String(reflecting: request)

        for value in Self.cardValues + Self.payerValues {
            XCTAssertFalse(
                reflection.contains(value),
                "the reflection carries \"\(value)\""
            )
        }
    }

    func testDescribingTheEnteredInstrumentDataExposesNoPayerValues() {
        for value in Self.cardValues {
            XCTAssertFalse(
                String(describing: Self.enteredCard).contains(value),
                "the card data's description carries \"\(value)\""
            )
        }
        for value in Self.bankValues {
            XCTAssertFalse(
                String(describing: Self.enteredBankAccount).contains(value),
                "the bank data's description carries \"\(value)\""
            )
        }

        XCTAssertEqual(String(describing: PayabliPayInMethodInput.card(Self.enteredCard)), "PayabliPayInMethodInput.card")
        XCTAssertEqual(
            String(describing: PayabliPayInMethodInput.bankAccount(Self.enteredBankAccount)),
            "PayabliPayInMethodInput.bankAccount"
        )
    }

    func testDescribingAPaymentMethodsCasesExposesNoMethodValues() {
        let cases = [
            PayabliPayInPaymentMethod.card(PayabliPayInPaymentMethod.Card(
                data: Self.enteredCard,
                initiator: "payor",
                saveIfSuccess: true
            )),
            PayabliPayInPaymentMethod.bankAccount(PayabliPayInPaymentMethod.BankAccount(data: Self.enteredBankAccount)),
            PayabliPayInPaymentMethod.stored(PayabliPayInPaymentMethod.Stored(
                method: .card,
                storedMethodId: Self.storedMethodId
            )),
            PayabliPayInPaymentMethod.cloudDevice(PayabliPayInPaymentMethod.CloudDevice(device: Self.device)),
            PayabliPayInPaymentMethod.check(PayabliPayInPaymentMethod.Check(holderName: Self.checkHolderName)),
            PayabliPayInPaymentMethod.cash
        ]

        for method in cases {
            let description = String(describing: method)
            for value in Self.cardValues + Self.bankValues + [Self.storedMethodId, Self.device] {
                XCTAssertFalse(
                    description.contains(value),
                    "\(description) carries \"\(value)\""
                )
            }
        }
    }

    func testDescribingEachPaymentMethodPayloadExposesNoMethodValues() {
        let payloads: [Any] = [
            PayabliPayInPaymentMethod.Card(data: Self.enteredCard, initiator: "payor", saveIfSuccess: true),
            PayabliPayInPaymentMethod.BankAccount(data: Self.enteredBankAccount),
            PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: Self.storedMethodId),
            PayabliPayInPaymentMethod.CloudDevice(device: Self.device),
            PayabliPayInPaymentMethod.Check(holderName: Self.checkHolderName)
        ]
        let values = Self.cardValues + Self.bankValues + [Self.storedMethodId, Self.device, Self.checkHolderName]

        for payload in payloads {
            for rendered in [String(describing: payload), String(reflecting: payload)] {
                for value in values {
                    XCTAssertFalse(rendered.contains(value), "\(rendered) carries \"\(value)\"")
                }
            }
        }
    }

    func testNoPrintingRouteShowsAStoredMethodsIdentifiers() throws {
        let stored = PayabliPayInStoredMethod(
            storedMethodId: Self.storedMethodId,
            method: .card,
            methodReferenceId: "ref_8822",
            customerId: 987_654_321
        )
        let charged = PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: Self.storedMethodId)
        let holders: [Any] = [
            stored,
            PayabliPayInResult(storedPaymentMethod: stored),
            PayabliPayInFormSuccess.method(stored),
            PayabliPayInStoredMethodObjC(stored),
            charged,
            PayabliPayInPaymentMethod.stored(charged),
            PayabliPayInRequest(
                paymentMethod: .stored(charged),
                options: PayabliPayInRequestConfiguration(paymentDetails: Self.details)
            ),
            try XCTUnwrap(PayabliPayInRequestObjC.stored(storedMethodId: Self.storedMethodId, method: "card", totalAmount: 1))
        ]

        for holder in holders {
            var dumped = ""
            dump(holder, to: &dumped)
            for (route, rendered) in [
                ("describing", String(describing: holder)),
                ("reflecting", String(reflecting: holder)),
                ("dump", dumped)
            ] {
                for value in [Self.storedMethodId, "ref_8822", "987654321"] {
                    XCTAssertFalse(rendered.contains(value), "\(route) shows an identifier of \(type(of: holder))")
                }
            }
        }
    }

    func testAStoredMethodPrintsItsTypeAloneAndMirrorsNoField() {
        let stored = PayabliPayInStoredMethod(
            storedMethodId: Self.storedMethodId,
            method: .card,
            methodReferenceId: nil,
            customerId: nil
        )
        let charged = PayabliPayInPaymentMethod.Stored(method: .card, storedMethodId: Self.storedMethodId)

        XCTAssertEqual(String(describing: stored), "PayabliPayInStoredMethod")
        XCTAssertEqual(String(describing: charged), "PayabliPayInPaymentMethod.Stored")
        XCTAssertEqual(Mirror(reflecting: stored).children.count, 0)
        XCTAssertEqual(Mirror(reflecting: charged).children.count, 0)
        let bridged = PayabliPayInStoredMethodObjC(stored)
        XCTAssertEqual(Mirror(reflecting: bridged).children.count, 0)
        XCTAssertTrue(String(describing: bridged).hasPrefix("<PayabliPayInStoredMethodObjC: 0x"), "keeps its address")
    }

    func testDescribingTheOptionsExposesNoPayerValues() {
        for value in Self.payerValues {
            XCTAssertFalse(
                String(describing: Self.payer).contains(value),
                "the customer data's description carries \"\(value)\""
            )
        }
        for value in Self.detailsValues {
            XCTAssertFalse(
                String(describing: Self.details).contains(value),
                "the payment details' description carries \"\(value)\""
            )
        }
        for value in Self.payerValues + [Self.methodDescription] {
            XCTAssertFalse(
                String(describing: PayabliPayInStoreOptions(
                    customerData: Self.payer,
                    vendorData: PayabliPayInVendorData(vendorId: 4, vendorNumber: "4781"),
                    methodDescription: Self.methodDescription
                )).contains(value),
                "the storage options' description carries \"\(value)\""
            )
        }
        for value in Self.payerValues + Self.detailsValues + [Self.methodDescription] {
            XCTAssertFalse(
                String(describing: PayabliPayInRequestConfiguration(
                    paymentDetails: Self.details,
                    customerData: Self.payer,
                    orderDescription: Self.methodDescription
                )).contains(value),
                "the request configuration's description carries \"\(value)\""
            )
        }
    }

    // MARK: - Fixtures

    private static let enteredCard = PayabliPayInCardData(
        cardNumber: "4111111111111111",
        expiryMonth: 2,
        expiryYear: 2030,
        securityCode: "1234",
        holderName: "Jane Doe",
        postalCode: "33139"
    )

    private static let enteredBankAccount = PayabliPayInBankAccountData(
        accountNumber: "9876543210",
        routingNumber: "021000021",
        accountType: .checking,
        holderName: "Richard Roe"
    )

    private static let payer = PayabliPayInCustomerData(
        billingEmail: "ada@example.com",
        firstName: "Ada",
        lastName: "Lovelace"
    )

    private static let details = PayabliPayInPaymentDetails(
        totalAmount: 15.25,
        serviceFee: 1.5,
        currency: .usd
    )

    private static let methodDescription = "House account"
    private static let storedMethodId = "stm_4111"
    private static let device = "device-99"
    private static let checkHolderName = "Jane Doe"

    private static var cardValues: [String] {
        ["4111111111111111", "02/30", "Jane Doe", "1234", "33139"]
    }

    private static var bankValues: [String] {
        ["9876543210", "Richard Roe", "021000021"]
    }

    private static var payerValues: [String] {
        ["Ada", "Lovelace", "ada@example.com"]
    }

    private static var detailsValues: [String] {
        ["15.25", "1.5", "USD"]
    }
}

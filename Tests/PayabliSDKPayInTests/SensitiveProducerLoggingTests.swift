import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A type that holds a payment method, a payer's data or a payment request is not `PayabliLoggable`, so no log record
/// can interpolate one.
final class SensitiveProducerLoggingTests: XCTestCase {
    func testNoSensitiveProducerIsLoggable() {
        let producers: [(name: String, type: Any.Type)] = [
            ("PayabliPayInRequest", PayabliPayInRequest.self),
            ("PayabliPayInStoreRequest", PayabliPayInStoreRequest.self),
            ("PayabliPayInPaymentMethod", PayabliPayInPaymentMethod.self),
            ("PayabliPayInMethodInput", PayabliPayInMethodInput.self),
            ("PayabliPayInCardData", PayabliPayInCardData.self),
            ("PayabliPayInBankAccountData", PayabliPayInBankAccountData.self),
            ("PayabliPayInCustomerData", PayabliPayInCustomerData.self),
            ("PayabliPayInPaymentDetails", PayabliPayInPaymentDetails.self),
            ("PayabliPayInStoredMethod", PayabliPayInStoredMethod.self)
        ]

        for producer in producers {
            XCTAssertFalse(producer.type is any PayabliLoggable.Type, "\(producer.name) is loggable")
        }
    }
}

import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// A type that holds a credential, a device binding or a cardholder's data is not `PayabliLoggable`, so no log record
/// can interpolate one.
@available(iOS 18.0, *)
final class SensitiveProducerLoggingTests: XCTestCase {
    func testNoSensitiveProducerIsLoggable() {
        let producers: [(name: String, type: Any.Type)] = [
            ("AppAttestKeyId", AppAttestKeyId.self),
            ("AttestedDevice", AttestedDevice.self),
            ("AssertionHeaders", AssertionHeaders.self),
            ("TTPConfig", TTPConfig.self),
            ("FiservCardReader.Credentials", FiservCardReader.Credentials.self),
            ("PayabliTTPCustomerData", PayabliTTPCustomerData.self),
            ("PayabliTTPPaymentDetails", PayabliTTPPaymentDetails.self),
            ("PayabliTTPInvoiceData", PayabliTTPInvoiceData.self),
            ("CardReadRequest", CardReadRequest.self)
        ]

        for producer in producers {
            XCTAssertFalse(producer.type is any PayabliLoggable.Type, "\(producer.name) is loggable")
        }
    }
}

@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
@testable import PayabliSDKTapToPay
import XCTest

/// Each SDK domain a record may name is read from the error the SDK's own bridge hands an Objective-C caller.
final class ErrorDomainBridgeTests: XCTestCase {
    func testEachSdkDomainIsNamedFromTheErrorItsBridgeMakes() async {
        let tapToPay = TapToPayError(type: .deviceSetupRequired, reason: "r", detail: nil)
        let payIn = PayabliGenericError(type: .networkError, reason: "lost").toPayabliPayInNSError()
        var session: (any Error)?
        do {
            try await PayabliSessionObjC.initialize(
                tokenHandler: { completion in completion("tok", nil) },
                entryPoint: " ",
                environment: .sandbox
            )
        } catch {
            session = error
        }

        XCTAssertEqual(ErrorDomain(of: tapToPay), .tapToPay)
        XCTAssertEqual(ErrorDomain(of: tapToPay.toPayabliNSError()), .tapToPay)
        XCTAssertEqual(ErrorDomain(of: PayabliGenericError(type: .networkError, reason: "x").toPayabliNSError()), .tapToPay)
        XCTAssertEqual(ErrorDomain(of: payIn), .payIn)
        XCTAssertEqual(session.map(ErrorDomain.init(of:)), .session)
    }
}

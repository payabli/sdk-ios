@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

@available(iOS 16.7, *)
@MainActor
final class PayabliTTPSessionInitTests: XCTestCase {
    func testTwoFacadesShareTheSameSession() throws {
        let config = try PayabliConfig(
            entryPoint: "demo",
            environment: .sandbox,

            tokenProvider: { "shared-token" }
        )
        let session = PayabliSession(config: config, wiring: .production, sink: SdkStateSink(), predecessor: nil)

        let ttp1 = PayabliTTP(
            session: session,
            provider: MockTapToPayProvider(),
            attestation: MockDeviceAttestationService()
        )
        let ttp2 = PayabliTTP(
            session: session,
            provider: MockTapToPayProvider(),
            attestation: MockDeviceAttestationService()
        )

        // Both facades hold the same session reference.
        XCTAssertTrue(ttp1.session === ttp2.session)
    }
}

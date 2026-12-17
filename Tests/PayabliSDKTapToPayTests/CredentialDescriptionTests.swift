@testable import PayabliSDKTapToPay
import XCTest

/// A type holding the reader's keys reaches assertion failures and crash reports without passing the logger, so none
/// of its values may appear in what `String(describing:)`, `String(reflecting:)` or `dump` print.
final class CredentialDescriptionTests: XCTestCase {
    @available(iOS 18.0, *)
    func testTheReaderCredentialsPrintTheirEnvironmentAndNoValue() {
        let credentials = FiservCardReader.Credentials(
            secretKey: "secret-key-sentinel",
            apiKey: "api-key-sentinel",
            environment: .sandbox,
            currencyCode: "currency-sentinel",
            merchantId: "merchant-sentinel",
            appleTtpMerchantId: "apple-merchant-sentinel",
            merchantName: "merchant-name-sentinel",
            merchantCategoryCode: "category-sentinel",
            terminalId: "terminal-sentinel",
            terminalProfileId: "profile-sentinel"
        )

        XCTAssertEqual(String(describing: credentials), "Credentials(environment: sandbox)")
        for rendering in Self.renderings(of: credentials) {
            XCTAssertTrue(rendering.contains("sandbox"), rendering)
            XCTAssertFalse(rendering.contains("sentinel"), rendering)
        }
    }

    func testTheConfigurationPrintsHowManyCredentialsItCarriesAndNoValue() {
        let config = TTPConfig(providerCredentials: ["secretKey": "secret-sentinel", "apiKey": "api-sentinel"])

        XCTAssertEqual(String(describing: config), "TTPConfig(credentials: 2)")
        for rendering in Self.renderings(of: config) {
            XCTAssertTrue(rendering.contains("2"), rendering)
            XCTAssertFalse(rendering.contains("sentinel"), rendering)
        }
    }

    /// - Parameter value: the value to print.
    /// - Returns: what `String(describing:)`, `String(reflecting:)` and `dump` print for it.
    static func renderings(of value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), dumped]
    }
}

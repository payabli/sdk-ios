#if canImport(PayabliCardReaderCore)
    import CryptoKit
    @testable import PayabliCardReaderCore
    import XCTest

    /// The client request id a reader request carries is the one its signature covers.
    final class FiservRequestSigningTests: XCTestCase {
        private let config = FiservTTPConfig(
            secretKey: "test-secret",
            apiKey: "test-api-key",
            environment: .Sandbox,
            currencyCode: "USD",
            merchantId: "merchant",
            merchantName: "Merchant",
            merchantCategoryCode: "5999",
            terminalId: "terminal",
            terminalProfileId: "profile"
        )

        func testTheHeaderAndTheSignatureCarryTheSameClientRequestId() {
            let endpoint = FiservTTPEndpoint(config: config, method: .post, path: .charge("", ""))
            let clientRequestId = UUID().uuidString
            let body = #"{"amount":{"total":1.00}}"#
            let timestamp: Int64 = 1_765_000_000_000

            let headers = endpoint.httpHeaders(requestBody: body, clientRequestId: clientRequestId, timestamp: timestamp)

            XCTAssertEqual(headers["Client-Request-Id"], clientRequestId)
            let signed = Data("test-api-key\(clientRequestId)\(timestamp)\(body)".utf8)
            let key = SymmetricKey(data: Data("test-secret".utf8))
            let expected = Data(HMAC<SHA256>.authenticationCode(for: signed, using: key)).base64EncodedString()
            XCTAssertEqual(headers["Authorization"], expected)
        }

        func testADifferentClientRequestIdChangesTheSignature() {
            let endpoint = FiservTTPEndpoint(config: config, method: .post, path: .charge("", ""))
            let first = endpoint.httpHeaders(requestBody: "{}", clientRequestId: UUID().uuidString, timestamp: 1)
            let second = endpoint.httpHeaders(requestBody: "{}", clientRequestId: UUID().uuidString, timestamp: 1)

            XCTAssertNotEqual(first["Client-Request-Id"], second["Client-Request-Id"])
            XCTAssertNotEqual(first["Authorization"], second["Authorization"])
        }
    }
#endif

import PayabliSDKCore
@testable import PayabliSDKPayIn
import XCTest

/// A store the service reports as successful without naming the method reaches every caller as a failure, and
/// replaces nothing the flow already holds.
@MainActor
final class StoredMethodWithoutIdentifierTests: XCTestCase {
    func testTheLastStoredMethodStaysEmptyAfterAStoreWithNoIdentifier() async {
        let flow = PayInFixture.makeFlow(
            transport: RecordingIdempotencyTransport(body: Self.withoutIdentifier),
            key: "k1"
        )

        let failure = await PayInFixture.failure { _ = try await flow.storeMethod(Self.request) }

        XCTAssertTrue(failure is PayabliPayInError.Undecodable, "\(type(of: failure))")
        XCTAssertNil(flow.lastStoredPaymentMethod)
    }

    func testTheLastStoredMethodKeepsTheEarlierOneAfterAStoreWithNoIdentifier() async throws {
        let flow = PayInFixture.makeFlow(
            transport: RecordingIdempotencyTransport(bodies: [Self.stored, Self.withoutIdentifier]),
            key: "k1"
        )

        _ = try await flow.storeMethod(Self.request)
        let failure = await PayInFixture.failure { _ = try await flow.storeMethod(Self.request) }

        XCTAssertTrue(failure is PayabliPayInError.Undecodable, "\(type(of: failure))")
        XCTAssertEqual(flow.lastStoredPaymentMethod?.storedMethodId, "stored-123")
    }

    func testTheObjectiveCStoreGetsNoMethodAndADecodingError() async {
        let bridge = PayabliPayInObjC(component: PayInFixture.makeFlow(
            transport: RecordingIdempotencyTransport(body: Self.withoutIdentifier),
            key: "k1"
        ))
        let wrapper = PayabliPayInStoreRequestObjC.card(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2030,
            securityCode: "999",
            holderName: "Jane Doe",
            postalCode: "12345"
        )

        let (method, error) = await withCheckedContinuation { continuation in
            bridge.storeMethod(wrapper) { method, error in continuation.resume(returning: (method, error)) }
        }

        XCTAssertNil(method)
        XCTAssertEqual(error?.code, 1014)
    }

    private static let request = PayabliPayInStoreRequest(
        instrument: .card(PayabliPayInCardData(
            cardNumber: "4111111111111111",
            expiryMonth: 2,
            expiryYear: 2030,
            securityCode: "999",
            holderName: "Jane Doe",
            postalCode: "12345"
        )),
        options: PayabliPayInStoreOptions()
    )

    private static let stored = Data("""
    {"responseText":"Success","isSuccess":true,"responseData":{"referenceId":"stored-123","resultCode":1}}
    """.utf8)

    private static let withoutIdentifier = Data("""
    {"responseText":"Success","isSuccess":true,"responseData":{"resultCode":1}}
    """.utf8)
}

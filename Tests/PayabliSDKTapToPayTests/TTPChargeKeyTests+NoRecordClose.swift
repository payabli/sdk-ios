import PayabliSDKCore
@testable import PayabliSDKTapToPay
import PayabliSDKTestUtils
import XCTest

// MARK: - A failed read's close the processor has no record of

@available(iOS 16.7, *)
extension TTPChargeKeyTests {
    /// A close refused with a no-record code lands by that code, the read and the key, and never by the refusal's
    /// wording. A refusal carrying the wording and no code lands as any other refused close.
    func testACloseRefusedWithANoRecordCodeLandsByThatCodeTheReadAndTheKey() async throws {
        enum Read { case failed, indeterminate, approved }
        struct Case {
            let code: String?
            let read: Read
            let resent: Bool
            let type: PayabliErrorType
            let capture: PayabliTTPCapture
            /// Whether the charge's key is released, or `nil` where the next charge cannot show it.
            let settlesKey: Bool?
        }
        let notClosed = PayabliErrorType.paymentNotClosed
        let cases = [
            Case(code: "E9070", read: .failed, resent: false, type: .paymentNotTaken, capture: .notCharged, settlesKey: true),
            Case(
                code: "E9071", read: .failed, resent: false, type: .merchantCredentialsRefused, capture: .notCharged,
                settlesKey: true
            ),
            Case(code: nil, read: .failed, resent: false, type: .tapNotCompleted, capture: .unknown, settlesKey: false),
            Case(code: "E9070", read: .failed, resent: true, type: .tapNotCompleted, capture: .unknown, settlesKey: false),
            Case(code: "E9071", read: .failed, resent: true, type: .tapNotCompleted, capture: .unknown, settlesKey: false),
            Case(code: "E9070", read: .indeterminate, resent: false, type: notClosed, capture: .unknown, settlesKey: false),
            Case(code: "E9071", read: .indeterminate, resent: false, type: notClosed, capture: .unknown, settlesKey: false),
            Case(code: "E9070", read: .approved, resent: false, type: notClosed, capture: .charged, settlesKey: nil),
            Case(code: "E9071", read: .approved, resent: false, type: notClosed, capture: .charged, settlesKey: nil)
        ]
        for testCase in cases {
            Self.wire.reset()
            let label = "\(testCase.code ?? "no code") closing a \(testCase.read) read on a \(testCase.resent ? "resent" : "fresh") key"
            let (ttp, provider) = try await makeReadyTTP(outcome: .indeterminate)
            if testCase.resent {
                _ = await failure { try await ttp.charge(paymentDetails: Self.details) }
            }
            switch testCase.read {
            case .failed: provider.readingResult = .failure(PayabliTTPError.nfcFailed(reason: "tap failed"))
            case .indeterminate: provider.readingResult = Self.read(.indeterminate)
            case .approved: provider.readingResult = Self.read(.approved)
            }
            if let code = testCase.code {
                Self.closeFindsNoRecord(code)
            } else {
                Self.wire.updateRefusal = "Unable to locate the transaction with the payment processor"
            }
            let sent = Self.wire.keys.count

            let told = await failure {
                try await ttp.charge(paymentDetails: Self.details, attempt: testCase.resent ? .retry : .newPayment)
            }

            XCTAssertEqual(told?.type, testCase.type, label)
            XCTAssertEqual(told?.capture, testCase.capture, label)
            XCTAssertEqual(told?.paymentTransId, "TXN-KEY", label)
            if testCase.type == .paymentNotTaken || testCase.type == .merchantCredentialsRefused {
                XCTAssertEqual(told?.httpStatus, 400, label)
                XCTAssertEqual(told?.rawCode, testCase.code, label)
                XCTAssertEqual(told?.detail, Self.wire.updateRefusal, label)
            }
            guard let settles = testCase.settlesKey else { continue }
            let key = Self.wire.keys[sent]
            Self.wire.updateRefusal = nil
            provider.readingResult = Self.read(.approved)
            _ = try? await ttp.charge(paymentDetails: Self.details, attempt: .retry)
            XCTAssertEqual(Self.wire.keys.last != key, settles, "\(label): the key was \(settles ? "kept" : "released")")
        }
    }
}

import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// What may be repeated about an error in a log or an event payload.
///
/// The rule these hold to: no reason travels, whoever wrote it. Classifying by
/// case was tried and does not hold, because the same case carries this SDK's own
/// words on one path and the service's on another, and the service's can quote
/// what was submitted. Both channels reach places a person did not choose to send
/// them, so what they carry is the case and details that are not free text.
final class ErrorSummaryTests: XCTestCase {
    /// The same case carries this SDK's words on one path and the service's on
    /// another, so no reason is repeated and the case is what the summary says.
    func testNoReasonIsRepeated() {
        let sdksOwnWords = "key unusable"
        let serversWords = "Card belongs to another merchant"

        XCTAssertEqual(ErrorSummary.of(PayabliTTPError.attestationFailed(reason: sdksOwnWords)).rendered, "attestationFailed")
        XCTAssertEqual(ErrorSummary.of(PayabliTTPError.configFailed(reason: serversWords)).rendered, "configFailed")
        XCTAssertEqual(ErrorSummary.of(PayabliTTPError.readerSetupFailed(reason: sdksOwnWords)).rendered, "readerSetupFailed")
        XCTAssertEqual(ErrorSummary.of(PayabliTTPError.activationFailed(reason: serversWords)).rendered, "activationFailed")
    }

    /// The charge cases carry what the service said about a charge, taken from the
    /// envelope in `TTPTransactionClient`.
    func testChargeFailuresAreNamedWithoutTheirReason() {
        let serversWords = "Card belongs to another merchant"

        XCTAssertEqual(ErrorSummary.of(PayabliTTPError.paymentNotOpened(reason: serversWords)).rendered, "paymentNotOpened")
        XCTAssertEqual(
            ErrorSummary.of(PayabliTTPError.updateFailed(reason: serversWords, paymentTransId: "TXN", capture: .unknown)).rendered,
            "updateFailed"
        )
    }

    /// Written out case by case, so a value the compiler renders differently one
    /// release to the next cannot change what host apps receive.
    func testTheSummaryIsNotAReflectedDescription() {
        let summary = ErrorSummary.of(PayabliTTPError.notReady(current: .idle)).rendered

        XCTAssertEqual(summary, "notReady(current: idle)")
    }

    /// Every case, with what it publishes. The summary is a contract with host
    /// apps, so a case whose text changes should fail here rather than reach one.
    ///
    /// A reason is passed wherever the case takes one, and none of them appears in
    /// what is published.
    func testEveryCasePublishesItsName() {
        let reason = "Card belongs to another merchant"
        let expected: [(PayabliTTPError, String)] = [
            (.notInitialized, "notInitialized"),
            (.invalidState(current: .ready, attempted: "4111111111111111"), "invalidState(current: ready)"),
            (.notReady(current: .attestingDevice), "notReady(current: attestingDevice)"),
            (.devicePendingActivation(), "devicePendingActivation"),
            (.tokenExpired, "tokenExpired"),
            (.attestationRevoked(reason: reason), "attestationRevoked"),
            (.attestationFailed(reason: reason), "attestationFailed"),
            (.deviceSetupRequired(reason: reason), "deviceSetupRequired"),
            (.deviceSetupRefused(reason: reason), "deviceSetupRefused"),
            (.entryPointRefused(reason: reason), "entryPointRefused"),
            (.configFailed(reason: reason), "configFailed"),
            (.cardPresentNotEnabled(), "cardPresentNotEnabled"),
            (.readerSetupFailed(reason: reason), "readerSetupFailed"),
            (.readerHardwareUnsupported, "readerHardwareUnsupported"),
            (.readerUnavailable(reason: reason), "readerUnavailable"),
            (.guardFailed(reason: reason), "guardFailed"),
            (.readerDeviceRefused(reason: reason), "readerDeviceRefused"),
            (.nfcFailed(reason: reason), "nfcFailed"),
            (.activationFailed(reason: reason), "activationFailed"),
            (.activationCodeMalformed, "activationCodeMalformed"),
            (.networkError(reason: reason), "networkError"),
            (.paymentNotOpened(reason: reason), "paymentNotOpened"),
            (.updateFailed(reason: reason, paymentTransId: "TXN", capture: .unknown), "updateFailed"),
            (.termsNotAccepted, "termsNotAccepted"),
            (.readerOSVersionNotSupported(), "readerOSVersionNotSupported"),
            (.cardDeclined(paymentTransId: "TXN"), "cardDeclined"),
            (.outcomeUnknown(paymentTransId: "TXN"), "outcomeUnknown"),
            (.paymentNotTaken(paymentTransId: "TXN", detail: reason), "paymentNotTaken"),
            (.merchantCredentialsRefused(paymentTransId: "TXN", detail: reason), "merchantCredentialsRefused")
        ]

        for (error, published) in expected {
            let summary = ErrorSummary.of(error).rendered

            XCTAssertEqual(summary, published)
            XCTAssertFalse(summary.contains(reason), summary)
        }
    }

    /// Each state by name, because an `@objc` enum renders as its raw value and a
    /// log that says `rawValue: 6` costs the reader a trip to the source.
    func testEveryStateIsNamed() {
        let expected: [(PayabliTTPSessionState, String)] = [
            (.idle, "idle"),
            (.attestingDevice, "attestingDevice"),
            (.fetchingConfig, "fetchingConfig"),
            (.initializingReader(percent: nil), "initializingReader"),
            (.ready, "ready"),
            (.sessionExpired, "sessionExpired"),
            (.reinitializing, "reinitializing"),
            (.pendingActivation(activationId: "dev"), "pendingActivation"),
            (.pendingTerms, "pendingTerms"),
            (.failed(reason: .sdkInternalError), "failed"),
            (.charging(activity: .waitingForCard), "charging")
        ]

        for (state, name) in expected {
            XCTAssertEqual(ErrorSummary.of(PayabliTTPError.notReady(current: state)).rendered, "notReady(current: \(name))")
        }
    }

    func testATypedServiceErrorReducesToItsCode() {
        let error = PayabliGenericError(type: .tokenExpired, reason: "The signature key was not found")

        let summary = ErrorSummary.of(error).rendered

        XCTAssertEqual(summary, PayabliErrorType.tokenExpired.rawValue)
        XCTAssertFalse(summary.contains("signature key"), summary)
    }

    /// The code tells a refused card from a broken service. The summary carries what
    /// it does not: which decline, and which status.
    func testADeclineIsNotTheSameSummaryAsAServerFailure() throws {
        let decline = try Self.serviceDecline(#"{"code":"D2001","reason":"Do not honor","explanation":"Contact issuer"}"#)
        let server = try JSONDecoder().decode(
            PayabliServerError.self,
            from: Data(#"{"title":"Internal server error","status":500}"#.utf8)
        ).carrying(httpStatus: 503, rawCode: nil, retryAfter: nil)

        let declineSummary = ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered
        let serverSummary = ErrorSummary.of(PayabliPaymentError.server(server)).rendered

        XCTAssertEqual(declineSummary, "decline(D2001)")
        XCTAssertEqual(serverSummary, "server(503)")
        XCTAssertFalse(declineSummary.contains("Do not honor"), declineSummary)
        XCTAssertFalse(serverSummary.contains("Internal server error"), serverSummary)
    }

    func testADeclineWithoutACodeSaysSo() throws {
        let decline = try JSONDecoder().decode(
            PayabliDeclineError.self,
            from: Data(#"{"reason":"Do not honor","explanation":"Contact issuer"}"#.utf8)
        )

        let summary = ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered

        XCTAssertEqual(summary, "decline(no code)")
        XCTAssertFalse(summary.contains("Do not honor"), summary)
    }

    /// Only the service's answer names a decline's code in a record: a decline a host decodes from its own JSON carries
    /// no code a record shows, and its summary writes `[unexpected]`.
    func testADeclineDecodedFromAHostsJsonIsSummarizedAsUnexpected() throws {
        for body in [#"{"code":"D2001"}"#, #"{"code":"123"}"#, #"{"code":"0425"}"#] {
            let decline = try JSONDecoder().decode(PayabliDeclineError.self, from: Data(body.utf8))

            XCTAssertNil(decline.loggedCode, body)
            XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered, "decline([unexpected])", body)
        }
    }

    /// The code a decline's summary names is read from the same field, in the same form, as the decline's `rawCode`.
    func testADeclineNamesOnlyTheCodeItCarries() throws {
        let rows: [(body: String, rawCode: String?, summary: String)] = [
            (#"{"code":"D0329"}"#, "D0329", "decline(D0329)"),
            (#"{"responseCode":5001}"#, "5001", "decline(5001)"),
            (#"{"code":"X","responseCode":3}"#, "X", "decline([unexpected])"),
            (#"{"code":3,"responseCode":5001}"#, "5001", "decline(5001)"),
            (#"{"responseCode":"0425"}"#, "425", "decline([unexpected])"),
            (#"{"responseCode":"425"}"#, "425", "decline(425)"),
            (#"{"responseCode":10001}"#, "10001", "decline([unexpected])"),
            (#"{"reason":"r"}"#, nil, "decline(no code)")
        ]
        for row in rows {
            let decline = try Self.serviceDecline(row.body)

            XCTAssertEqual(decline.rawCode, row.rawCode, row.body)
            XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered, row.summary, row.body)
        }
    }

    /// A decline that carries a code no record may show is written `[unexpected]`, never as carrying none.
    func testADeclineWhoseCodeIsNotLoggedIsWrittenUnexpected() throws {
        let rows: [(body: String, rawCode: String?, summary: String)] = [
            (#"{"responseCode":"0425"}"#, "425", "decline([unexpected])"),
            (#"{"responseCode":"012"}"#, "12", "decline([unexpected])"),
            (#"{"responseCode":"+12"}"#, "12", "decline([unexpected])"),
            (#"{"reason":"Do not honor"}"#, nil, "decline(no code)")
        ]
        for row in rows {
            let decline = try Self.serviceDecline(row.body)

            XCTAssertEqual(decline.rawCode, row.rawCode, row.body)
            XCTAssertNil(decline.loggedCode, row.body)
            XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered, row.summary, row.body)
        }
    }

    func testADeclineCodeOfAnotherShapeIsWrittenUnexpected() throws {
        let decline = try Self.serviceDecline(#"{"code":"4111111111111111","reason":"Do not honor"}"#)

        XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.decline(decline)).rendered, "decline([unexpected])")
    }

    func testAServerFailureWithoutAStatusSaysSo() throws {
        let server = try JSONDecoder().decode(
            PayabliServerError.self,
            from: Data(#"{"title":"Internal server error"}"#.utf8)
        )

        XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.server(server)).rendered, "server(no status)")
    }

    /// The response is the authority on what was answered. A 5xx whose body will not decode carries no
    /// `status` of its own, and reading the body alone reported it as having no status at all.
    func testAServerFailureNamesTheResponseStatusRatherThanTheOneInTheBody() throws {
        let undecodable = try XCTUnwrap(
            mappedServerError(status: 503, body: "<html>gateway</html>"),
            "a 503 has to map to a server error"
        )
        XCTAssertEqual(ErrorSummary.of(PayabliPaymentError.server(undecodable)).rendered, "server(503)")

        let disagreeing = try XCTUnwrap(
            mappedServerError(status: 503, body: #"{"status":500}"#),
            "a 503 has to map to a server error"
        )
        XCTAssertEqual(
            ErrorSummary.of(PayabliPaymentError.server(disagreeing)).rendered,
            "server(503)",
            "the body does not get to rename the status"
        )
    }

    private func mappedServerError(status: Int, body: String) -> PayabliServerError? {
        let response = PayabliResponse(statusCode: status, headers: [:], body: Data(body.utf8))
        do {
            try mapPayabliHTTPError(response: response)
            return nil
        } catch let PayabliPaymentError.server(server) {
            return server
        } catch {
            return nil
        }
    }

    /// The umbrella bridges to a domain and an ordinal on its own, which is the
    /// `error 1` shape this SDK stopped showing anyone.
    func testTheUmbrellaIsUnwrappedBeforeItsCodeIsRead() throws {
        // Decoded rather than constructed, as the core tests do: the memberwise
        // initialiser of a public `Decodable` struct is internal.
        let body = Data(#"{"title":"Validation failed","status":400,"detail":"Card belongs to another merchant"}"#.utf8)
        let validation = try JSONDecoder().decode(PayabliValidationError.self, from: body)

        let summary = ErrorSummary.of(PayabliPaymentError.validation(validation)).rendered

        XCTAssertEqual(summary, PayabliErrorType.validation.rawValue)
        XCTAssertFalse(summary.contains("another merchant"), summary)
    }

    func testAPlatformErrorReportsItsDomainAndCode() {
        let error = NSError(
            domain: "NSURLErrorDomain",
            code: -1009,
            userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."]
        )

        let summary = ErrorSummary.of(error).rendered

        XCTAssertEqual(summary, "NSURLErrorDomain(-1009)")
        XCTAssertFalse(summary.contains("offline"), summary)
    }

    func testACancelledTaskIsNamedByItsDomain() {
        XCTAssertEqual(ErrorSummary.of(CancellationError()).rendered, "Swift.CancellationError(1)")
    }

    func testAnErrorFromADomainNoOneListedIsWrittenOther() {
        let error = NSError(domain: "Jane Smith", code: 3)

        XCTAssertEqual(ErrorSummary.of(error).rendered, "other(3)")
    }

    /// A decline as the transport reads it from a 402 answer.
    ///
    /// - Parameter body: the answer's body.
    /// - Returns: the decline `mapPayabliHTTPError` throws.
    private static func serviceDecline(_ body: String) throws -> PayabliDeclineError {
        do {
            try mapPayabliHTTPError(response: PayabliResponse(statusCode: 402, headers: [:], body: Data(body.utf8)))
        } catch let PayabliPaymentError.decline(decline) {
            return decline
        }
        throw NotADecline()
    }

    private struct NotADecline: Error {}
}

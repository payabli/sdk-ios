@testable import PayabliSDKTapToPay
import XCTest

#if canImport(PayabliCardReaderCore) && canImport(ProximityReader)
    import PayabliCardReaderCore
    import ProximityReader
#endif

@available(iOS 16.7, *)
final class FiservCardReaderTests: XCTestCase {
    func testProviderId() {
        XCTAssertEqual(FiservCardReader.providerId, "fiserv")
    }

    func testTheGatewaysOwnStateDecidesApprovedDeclinedOrNeither() {
        let cases: [(String?, CardReadOutcome)] = [
            ("CAPTURED", .approved),
            ("AUTHORIZED", .approved),
            ("authorized", .approved),
            ("DECLINED", .declined),
            ("VOIDED", .indeterminate),
            ("WAITING", .indeterminate),
            ("SOMETHING_NEW", .indeterminate),
            (nil, .indeterminate)
        ]
        for (state, expected) in cases {
            XCTAssertEqual(FiservCardReader.outcome(ofGatewayState: state), expected, "\(state ?? "nil")")
        }
    }

    #if canImport(PayabliCardReaderCore)
        /// The state is read from where the gateway's response puts it, and a response without one is neither.
        func testTheStateIsReadFromTheGatewaysResponse() throws {
            let cases: [(String, String?)] = [
                (#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"DECLINED"}}"#, "DECLINED"),
                (#"{"gatewayResponse":{"transactionType":"CHARGE"}}"#, nil),
                (#"{"source":{"brand":"VISA"}}"#, nil)
            ]
            for (json, state) in cases {
                let response = try JSONDecoder().decode(Models.CommerceHubResponse.self, from: Data(json.utf8))
                XCTAssertEqual(response.gatewayResponse?.transactionState, state, json)
            }
        }

        /// What `startReading` returns for a response the reader handed back, declined or neither included.
        func testTheReadResultCarriesTheGatewaysOutcomeAndState() throws {
            let cases: [(String, CardReadOutcome, String?)] = [
                (#"{"gatewayResponse":{"transactionState":"CAPTURED"}}"#, .approved, "CAPTURED"),
                (#"{"gatewayResponse":{"transactionState":"DECLINED"}}"#, .declined, "DECLINED"),
                (#"{"gatewayResponse":{"transactionState":"WAITING"}}"#, .indeterminate, "WAITING"),
                (#"{"source":{"brand":"VISA"}}"#, .indeterminate, nil),
                (#"{"gatewayResponse":{"transactionType":"CANCEL","transactionState":"DECLINED"}}"#, .indeterminate, "DECLINED"),
                (#"{"gatewayResponse":{"transactionType":"CANCEL","transactionState":"CAPTURED"}}"#, .indeterminate, "CAPTURED"),
                (#"{"gatewayResponse":{"transactionType":"CANCEL","transactionState":"VOIDED"}}"#, .indeterminate, "VOIDED")
            ]
            for (json, outcome, state) in cases {
                let response = try JSONDecoder().decode(Models.CommerceHubResponse.self, from: Data(json.utf8))
                let result = try FiservCardReader.readResult(from: response)
                XCTAssertEqual(result.outcome, outcome, json)
                XCTAssertEqual(result.providerState, state, json)
                XCTAssertNotNil(result.providerResponseJSON, "the response is still forwarded whatever it says")
            }
        }
    #endif

    /// The test bundle cannot run below 16.7, so the refusal is checked on the version itself.
    func testEligibilityRefusesAnOSBelow16Point7() {
        let version = { (minor: Int, patch: Int) in
            OperatingSystemVersion(majorVersion: 16, minorVersion: minor, patchVersion: patch)
        }
        XCTAssertFalse(FiservCardReader.supportsTapToPay(version(0, 0)))
        XCTAssertFalse(FiservCardReader.supportsTapToPay(version(6, 9)))
        XCTAssertTrue(FiservCardReader.supportsTapToPay(version(7, 0)))
        XCTAssertTrue(FiservCardReader.supportsTapToPay(
            OperatingSystemVersion(majorVersion: 17, minorVersion: 0, patchVersion: 0)
        ))
        XCTAssertFalse(FiservCardReader.supportsTapToPay(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 8, patchVersion: 0)
        ))
    }

    /// Eligibility is platform/hardware-only and is called before
    /// `/config` delivers credentials — so a fresh reader on a supported device
    /// must report `success`.
    func testEligibilityIsPlatformOnly() async {
        let reader = FiservCardReader()
        let result = await reader.checkEligibility()
        #if os(iOS)
            // On a real iPhone `success`; on a device the platform cannot arm, the
            // refusal is the hardware's own and never about credentials.
            if case let .failure(error) = result {
                guard case .readerHardwareUnsupported = error else {
                    XCTFail("eligibility refused for another cause: \(error)")
                    return
                }
            }
        #else
            if case .success = result {
                XCTFail("non-iOS must fail eligibility")
            }
        #endif
    }

    #if canImport(PayabliCardReaderCore)
        /// A device the platform does not support says so under the hardware
        /// refusal's own code, without a wire.
        func testAnUnsupportedPlatformReportsTheHardwaresOwnCode() async {
            let reader = FiservCardReader()
            reader.setPlatformSupportSource(false)

            let result = await reader.checkEligibility()

            guard case let .failure(error) = result else {
                return XCTFail("eligibility succeeded on a device the platform refuses")
            }
            let host = TapToPayErrorTranslation.hostError(for: error)
            XCTAssertEqual((host as? TapToPayError)?.type, .deviceHardwareUnsupported, "\(error)")
        }
    #endif

    func testPrepareReaderRequiresCredentials() async {
        let reader = FiservCardReader()
        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected a refusal before the reader is armed")
        } catch let PayabliTTPError.guardFailed(reason, _) {
            XCTAssertTrue(
                reason.lowercased().contains("credentials"),
                "unexpected reason: \(reason)"
            )
        } catch let PayabliTTPError.readerSetupFailed(reason, _) {
            XCTAssertTrue(
                reason.lowercased().contains("ios-only"),
                "unexpected reason: \(reason)"
            )
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    #if canImport(PayabliCardReaderCore)
        /// A reader asked to prepare with no credentials held is this SDK's own
        /// defect, and reports it under that code.
        func testPreparingAReaderWithNoCredentialsIsTheSDKsOwnDefect() async {
            do {
                try await FiservCardReader().prepareReader { _ in }
                XCTFail("prepare proceeded with no credentials held")
            } catch {
                let host = TapToPayErrorTranslation.hostError(for: error)
                XCTAssertEqual((host as? TapToPayError)?.type, .sdkInternalError, "\(error)")
            }
        }
    #endif

    func testConfigureWithFullCredentialsSucceeds() throws {
        let reader = FiservCardReader()
        try reader.configure(credentials: [
            "secretKey": "s",
            "apiKey": "a",
            "environment": "sandbox",
            "currencyCode": "USD",
            "merchantId": "m",
            "appleTtpMerchantId": "atm",
            "merchantName": "Test",
            "merchantCategoryCode": "1000",
            "terminalId": "t",
            "terminalProfileId": "tp"
        ])
    }

    private static let complete = [
        "secretKey": "s", "apiKey": "a", "merchantId": "m", "terminalId": "t",
        "environment": "production", "currencyCode": "USD"
    ]

    /// Absent, empty and whitespace-only are one case, and the refusal carries no field name.
    func testABlankRequiredCredentialIsRefusedAsUnusable() {
        let complete = Self.complete
        for key in complete.keys.sorted() {
            for value in [nil, "", "  \n"] as [String?] {
                var raw = complete
                raw[key] = value
                do {
                    try FiservCardReader().configure(credentials: raw)
                    XCTFail("\(key)=\(String(describing: value)) was accepted")
                } catch PayabliTTPError.readerCredentialsUnusable {
                } catch {
                    XCTFail("\(key)=\(String(describing: value)): wrong error \(error)")
                }
            }
        }
    }

    func testCompleteCredentialsAreAccepted() throws {
        try FiservCardReader().configure(credentials: Self.complete)
    }

    /// Only `production` and `sandbox` arm a reader, read in any case and spacing; any other name is refused.
    func testAnEnvironmentTheReaderDoesNotKnowIsRefusedAsUnusable() throws {
        for value in ["qa", "int", "cat", "prod", "staging", "production-eu"] {
            var raw = Self.complete
            raw["environment"] = value
            XCTAssertThrowsError(try FiservCardReader().configure(credentials: raw), value) { error in
                guard case PayabliTTPError.readerCredentialsUnusable = error else {
                    return XCTFail("\(value): wrong error \(error)")
                }
            }
        }
        let known: [(String, FiservCardReader.ReaderEnvironment)] = [
            ("production", .production), (" Production\n", .production), ("sandbox", .sandbox), ("SANDBOX", .sandbox)
        ]
        for (value, expected) in known {
            var raw = Self.complete
            raw["environment"] = value
            let reader = FiservCardReader()
            try reader.configure(credentials: raw)
            XCTAssertEqual(reader.storedCredentials()?.environment, expected, value)
        }
    }

    #if canImport(PayabliCardReaderCore)
        func testEachEnvironmentArmsTheReaderAgainstItsOwnVendorEnvironment() {
            let expected: [FiservCardReader.ReaderEnvironment: FiservTTPEnvironment] = [
                .production: .Production, .sandbox: .Sandbox
            ]
            for environment in FiservCardReader.ReaderEnvironment.allCases {
                XCTAssertEqual(FiservCardReader.vendorEnvironment(environment), expected[environment], "\(environment)")
            }
        }
    #endif

    /// A reader is armed in USD only, read in any case and spacing; any other currency is refused before it is armed.
    func testACurrencyOtherThanUSDIsRefusedAsUnusable() throws {
        for value in ["AUD", "CAD", "840", "US"] {
            var raw = Self.complete
            raw["currencyCode"] = value
            XCTAssertThrowsError(try FiservCardReader().configure(credentials: raw), value) { error in
                guard case PayabliTTPError.readerCredentialsUnusable = error else {
                    return XCTFail("\(value): wrong error \(error)")
                }
            }
        }
        for value in ["USD", "usd", " Usd\n"] {
            var raw = Self.complete
            raw["currencyCode"] = value
            let reader = FiservCardReader()
            try reader.configure(credentials: raw)
            XCTAssertEqual(reader.storedCredentials()?.currencyCode, "USD", value)
        }
    }

    func testRequiredValuesAreStoredWithoutSurroundingSpace() throws {
        var raw = Self.complete
        for key in ["secretKey", "apiKey", "merchantId", "terminalId", "currencyCode"] {
            raw[key] = " \(Self.complete[key] ?? "")\n"
        }
        let reader = FiservCardReader()
        try reader.configure(credentials: raw)
        let stored = try XCTUnwrap(reader.storedCredentials())
        XCTAssertEqual(
            [stored.secretKey, stored.apiKey, stored.merchantId, stored.terminalId, stored.currencyCode],
            ["s", "a", "m", "t", "USD"]
        )
    }

    func testCleanUpClearsCredentials() async {
        let reader = FiservCardReader()
        reader.setCredentials(
            FiservCardReader.Credentials(
                secretKey: "s",
                apiKey: "a",
                environment: .sandbox,
                currencyCode: "USD",
                merchantId: "m",
                appleTtpMerchantId: "atm",
                merchantName: "Test",
                merchantCategoryCode: "1000",
                terminalId: "t",
                terminalProfileId: "tp"
            )
        )
        await reader.cleanUp()
        // After cleanUp, prepareReader should fail because credentials are gone.
        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected failure after cleanUp")
        } catch PayabliTTPError.guardFailed {
            // expected
        } catch PayabliTTPError.readerSetupFailed {
            // the build without the reader core, which has no reader to prepare
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// With no reader there is nothing to ask, and the adapter says so rather than
    /// answering `false`. A caller cannot otherwise tell a merchant who has not
    /// accepted from a reader that was never prepared.
    ///
    /// The answering branches are covered below, through `setLinkStateSource`,
    /// and the setup path through `setReaderFactory`. What no test here reaches
    /// is a real reader: `isAccountLinked()` needs `PaymentCardReader`, which a
    /// simulator has none of, so what a live platform answers for an unaccepted
    /// merchant is proved on the manual device tier and nowhere else.
    func testTermsCannotBeAnsweredWithoutAPreparedReader() async {
        let reader = FiservCardReader()
        do {
            _ = try await reader.areTermsAccepted()
            XCTFail("expected failure with no prepared reader")
        } catch PayabliTTPError.guardFailed {
            // expected
        } catch PayabliTTPError.readerSetupFailed {
            // the build without the reader core, which has no reader to ask
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testTermsAreReportedAcceptedWhenTheReaderSaysSo() async throws {
        let reader = FiservCardReader()
        reader.setLinkStateSource(StubLinkState(.success(true)))

        let accepted = try await reader.areTermsAccepted()

        XCTAssertTrue(accepted)
    }

    func testTermsAreReportedUnacceptedWhenTheReaderSaysSo() async throws {
        let reader = FiservCardReader()
        reader.setLinkStateSource(StubLinkState(.success(false)))

        let accepted = try await reader.areTermsAccepted()

        XCTAssertFalse(accepted)
    }

    func testPresentingReachesTheReader() async throws {
        let reader = FiservCardReader()
        let source = StubLinkState(.success(false))
        reader.setLinkStateSource(source)

        try await reader.presentTerms()

        XCTAssertEqual(source.linkAccountCalls, 1)
    }

    /// The sheet needs the session token the reader obtained, so there is nothing to present from
    /// before one is prepared. That is a different answer from the merchant declining, and a caller
    /// showing a terms screen has to tell them apart.
    func testPresentingWithoutAReaderSaysSoRatherThanFailingQuietly() async {
        let reader = FiservCardReader()

        do {
            try await reader.presentTerms()
            XCTFail("expected the missing reader to surface")
        } catch PayabliTTPError.guardFailed {
            // expected
        } catch PayabliTTPError.readerSetupFailed {
            // the build without the reader core, which has no reader to present from
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// A charge reaches the read only from a ready session, so a reader missing there is the session gone
    /// between the opening and the read, and no card was touched.
    func testReadingWithoutAReaderIsTheSessionsExpiryAndChargesNothing() async {
        let reader = FiservCardReader()

        do {
            _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "TXN"))
            XCTFail("expected the missing reader to surface")
        } catch let PayabliTTPError.readerSessionExpired(_, capture) {
            XCTAssertEqual(capture, .notCharged)
        } catch PayabliTTPError.readerSetupFailed {
            // the build without the reader core, which has no reader to read with
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// A platform failure while presenting keeps its shape rather than reading as a dismissal.
    func testAReaderThatRaisesWhilePresentingIsMapped() async {
        let reader = FiservCardReader()
        struct PlatformFailure: Error {}
        reader.setLinkStateSource(StubLinkState(.success(false), linkResult: .failure(PlatformFailure())))

        do {
            try await reader.presentTerms()
            XCTFail("expected the reader's failure to surface")
        } catch PayabliTTPError.readerUnavailable {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// Dismissing the terms sheet fails as `.readerUnavailable` with the cancel prefix. The same
    /// `NSUserCancelledError` during a charge maps to `.nfcFailed`; presenting is not a card read.
    func testDismissingTheTermsSheetIsASetupFailureNotAnNfcOne() async {
        let reader = FiservCardReader()
        let cancel = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        reader.setLinkStateSource(StubLinkState(.success(false), linkResult: .failure(cancel)))

        do {
            try await reader.presentTerms()
            XCTFail("expected dismissal to surface")
        } catch let error as PayabliTTPError {
            guard case let .readerUnavailable(reason, _, _, _) = error else {
                return XCTFail("expected readerUnavailable, got \(error)")
            }
            XCTAssertTrue(
                reason.hasPrefix(PayabliTTPError.cancellationReasonPrefix),
                "cancel keeps the prefix a host already matches: \(reason)"
            )
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// A reader that raises is not a merchant who declined, so the failure keeps
    /// its own shape instead of collapsing into `false`.
    func testAReaderThatRaisesIsMappedRatherThanReportedAsUnaccepted() async {
        let reader = FiservCardReader()
        struct PlatformFailure: Error {}
        reader.setLinkStateSource(StubLinkState(.failure(PlatformFailure())))

        do {
            _ = try await reader.areTermsAccepted()
            XCTFail("expected the reader's failure to surface")
        } catch PayabliTTPError.readerUnavailable {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    // MARK: - Classifying a setup failure

    /// The refusal the platform raises over terms, rebuilt the way `FiservTTPReader` rebuilds it:
    /// its own error carrying the platform's.
    private var termsRefusal: Error {
        FiservTTPCardReaderError(
            title: PaymentCardReaderError.accountNotLinked.errorName,
            localizedDescription: PaymentCardReaderError.accountNotLinked.errorDescription,
            underlying: PaymentCardReaderError.accountNotLinked
        )
    }

    /// Drives `prepareReader()` against a stub reader, so nothing here reaches `PaymentCardReader`.
    private func preparedReader(_ stub: StubReaderSetup) -> FiservCardReader {
        let reader = FiservCardReader()
        reader.setCredentials(.init(
            secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: "USD",
            merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
            merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
        ))
        reader.setReaderFactory { _ in stub }
        return reader
    }

    /// Each session token request carries a new id, as the uppercase text of a UUID.
    func testEachPrepareRequestsTheTokenWithANewUUID() async throws {
        let stub = StubReaderSetup(linked: true)
        let reader = preparedReader(stub)

        try await reader.prepareReader { _ in }
        reader.setCredentials(Self.chargeCredentials)
        try await reader.prepareReader { _ in }

        let ids = stub.tokenRequestIds
        XCTAssertEqual(ids.count, 2)
        for id in ids {
            XCTAssertEqual(UUID(uuidString: id)?.uuidString, id, "not an uppercase UUID: \(id)")
        }
        XCTAssertNotEqual(ids.first, ids.last)
    }

    #if canImport(PayabliCardReaderCore)
        /// Each charge carries a new id, as the uppercase text of a UUID, and its answer is read from the response.
        func testEachChargeCarriesANewUUIDAndReadsTheResponse() async throws {
            let response = try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionState":"CAPTURED"}}"#.utf8)
            )
            let stub = StubReaderCharging(answer: .success(response))
            let reader = FiservCardReader()
            reader.setReader(stub)
            let request = CardReadRequest(amount: 1, merchantTransactionId: "tx")

            let first = try await reader.startReading(request)
            _ = try await reader.startReading(request)

            XCTAssertEqual(first.outcome, .approved)
            XCTAssertEqual(first.providerState, "CAPTURED")
            let ids = stub.clientRequestIds
            XCTAssertEqual(ids.count, 2)
            for id in ids {
                XCTAssertEqual(UUID(uuidString: id)?.uuidString, id, "not an uppercase UUID: \(id)")
            }
            XCTAssertNotEqual(ids.first, ids.last)
        }

        /// A declined cancel after a timed-out charge is a refused void, so the sale may have captured.
        func testADeclinedCancelInPlaceOfTheChargeIsNotADecline() async throws {
            let response = try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionType":"CANCEL","transactionState":"DECLINED"}}"#.utf8)
            )
            let reader = FiservCardReader()
            reader.setReader(StubReaderCharging(answer: .success(response)))

            let result = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx"))

            XCTAssertEqual(result.outcome, .indeterminate)
            XCTAssertEqual(result.providerState, "DECLINED")
        }

        /// A charge the reader fails surfaces as that failure, translated for the read, and a cleanup
        /// still releases the reader.
        func testAFailedChargeThrowsItsOwnFailureAndCleanupReleasesTheReader() async {
            let failure = URLError(.notConnectedToInternet)
            let stub = StubReaderCharging(answer: .failure(failure))
            let reader = FiservCardReader()
            reader.setReader(stub)

            do {
                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx"))
                XCTFail("the charge succeeded with the reader failing it")
            } catch {
                XCTAssertEqual(
                    String(describing: error),
                    String(describing: FiservCardReader.mapReadError(failure))
                )
            }
            XCTAssertEqual(stub.clientRequestIds.count, 1, "the charge never reached the reader")
            await reader.cleanUp()

            XCTAssertEqual(stub.finalizeCalls, 1)
        }
    #endif

    private static let chargeCredentials = FiservCardReader.Credentials(
        secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: "USD",
        merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
        merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
    )

    /// The terms case: the platform refuses to open a session and the merchant is not linked.
    ///
    /// The reader has to survive it. It holds the session token presenting the sheet needs, so
    /// clearing it would leave the host with a failure it cannot act on, which is the whole reason
    /// this failure is classified apart from the others.
    func testAnUnlinkedMerchantRefusedASessionIsTermsAndKeepsTheReader() async throws {
        let stub = StubReaderSetup(linked: false, sessionResult: .failure(termsRefusal))
        let reader = preparedReader(stub)

        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected the refusal to surface")
        } catch PayabliTTPError.termsNotAccepted {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }

        // Still there to present from and to ask again, which is what "kept" has to mean: a
        // torn-down reader answers `guardFailed` rather than an acceptance state.
        let accepted = try await reader.areTermsAccepted()
        XCTAssertFalse(accepted, "the merchant has not accepted, and the reader must still say so")
    }

    /// A merchant who is linked, whose session still fails, is an ordinary failure.
    ///
    /// This is the half the narrowed catch gets right: the follow-up question answers `true`, so
    /// the original error goes on unchanged rather than being read as a refusal over terms.
    func testALinkedMerchantWhoseSessionFailsIsAnOrdinaryFailure() async {
        let stub = StubReaderSetup(
            linked: true,
            sessionResult: .failure(PayabliTTPError.readerSetupFailed(reason: "connection lost"))
        )
        let reader = preparedReader(stub)

        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected the failure to surface")
        } catch PayabliTTPError.termsNotAccepted {
            XCTFail("a linked merchant's failure is not a terms refusal")
        } catch PayabliTTPError.readerSetupFailed {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// Failing before the session is opened is never the terms case.
    ///
    /// The token request is an ordinary network call, and a merchant who has not accepted is still
    /// unlinked while it fails, so without the scoping this would read as unaccepted terms.
    func testATokenFailureIsNeverTermsEvenForAnUnlinkedMerchant() async {
        let stub = StubReaderSetup(
            linked: false,
            tokenResult: .failure(PayabliTTPError.readerSetupFailed(reason: "no network"))
        )
        let reader = preparedReader(stub)

        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected the token failure to surface")
        } catch PayabliTTPError.termsNotAccepted {
            XCTFail("a token failure is not a terms refusal")
        } catch PayabliTTPError.readerSetupFailed {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }

        XCTAssertEqual(stub.initializeSessionCalls, 0, "the session must not be opened after this")
    }

    /// An operational failure is reported as itself even for a merchant who has not accepted.
    ///
    /// `initializeSession()` re-requests an expiring token before it prepares the reader, so a
    /// failure inside it need not be about terms. Acceptance state does not decide the answer;
    /// the platform's own error does.
    func testAnUnlinkedMerchantsOperationalFailureIsNotTerms() async {
        let stub = StubReaderSetup(
            linked: false,
            sessionResult: .failure(PayabliTTPError.readerSetupFailed(reason: "connection lost"))
        )
        let reader = preparedReader(stub)

        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected a failure")
        } catch PayabliTTPError.termsNotAccepted {
            XCTFail("an operational failure is not a terms refusal")
        } catch PayabliTTPError.readerSetupFailed {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// Setup never presents the sheet, which is the whole of this change.
    ///
    /// A merchant who has not accepted now reaches the terms state by the ordinary route: the
    /// platform refuses to open a session, and the host is told to ask. Nothing in setup asks on
    /// the merchant's behalf, so nobody meets the sheet by opening the application.
    func testPreparingNeverPresentsTheSheet() async {
        let stub = StubReaderSetup(linked: false, sessionResult: .failure(termsRefusal))
        let reader = preparedReader(stub)

        do {
            try await reader.prepareReader { _ in }
            XCTFail("expected the refusal to surface")
        } catch PayabliTTPError.termsNotAccepted {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }

        XCTAssertEqual(stub.linkAccountCalls, 0, "setup must never present the sheet")
    }

    /// A merchant who has accepted gets a prepared reader and is asked for nothing.
    func testPreparingAnAcceptedMerchantAsksForNothing() async throws {
        let stub = StubReaderSetup(linked: true)
        let reader = preparedReader(stub)

        try await reader.prepareReader { _ in }

        XCTAssertEqual(stub.linkAccountCalls, 0)
        XCTAssertEqual(stub.initializeSessionCalls, 1)
    }
}

/// A reader for the setup path, so `prepareReader()` can be driven without hardware.
///
/// `linked` is the merchant's acceptance, and `isAccountLinked()` answers from it throughout, the
/// way a real reader does. That is what makes the classification measurable: the question is asked
/// again after a failure, and a stub answering from a fixed script could not tell the cases apart.
private final class StubReaderSetup: ReaderSetup {
    private let lock = NSLock()
    private var linked: Bool
    private let tokenResult: Result<Void, Error>
    private let sessionResult: Result<Void, Error>

    private(set) var initializeSessionCalls = 0
    private(set) var linkAccountCalls = 0
    private(set) var tokenRequestIds: [String] = []

    /// Raised while the session is being opened, which is when a real reader
    /// reports its configuration progress.
    var eventsWhileOpening: [TapToPayReaderEvent] = []

    init(
        linked: Bool,
        tokenResult: Result<Void, Error> = .success(()),
        sessionResult: Result<Void, Error> = .success(())
    ) {
        self.linked = linked
        self.tokenResult = tokenResult
        self.sessionResult = sessionResult
    }

    func requestSessionToken(clientRequestId: String) async throws {
        lock.withLock { tokenRequestIds.append(clientRequestId) }
        try tokenResult.get()
    }

    func isAccountLinked() async throws -> Bool {
        lock.withLock { linked }
    }

    func linkAccount() async throws {
        lock.withLock {
            linkAccountCalls += 1
            linked = true
        }
    }

    func initializeSession(onReaderEvent: @escaping @MainActor (TapToPayReaderEvent) -> Void) async throws {
        lock.withLock { initializeSessionCalls += 1 }
        let scripted = eventsWhileOpening
        await MainActor.run {
            for event in scripted {
                onReaderEvent(event)
            }
        }
        try sessionResult.get()
    }
}

#if canImport(PayabliCardReaderCore)
    /// Charges in place of a reader, which cannot read a card without hardware, and records what each charge carried.
    private final class StubReaderCharging: ReaderCharging {
        private let lock = NSLock()
        private let answer: Result<Models.CommerceHubResponse, Error>

        private(set) var clientRequestIds: [String] = []
        private(set) var finalizeCalls = 0

        init(answer: Result<Models.CommerceHubResponse, Error>) {
            self.answer = answer
        }

        func charges(
            clientRequestId: String,
            amount _: Decimal,
            transactionType _: PaymentTransactionType,
            transactionDetailsRequest _: Models.TransactionDetailsRequest,
            referenceTransactionDetailsRequest _: Models.ReferenceTransactionDetailsRequest?,
            paymentTokenSourceRequest _: Models.PaymentTokenSourceRequest?
        ) async throws -> Models.CommerceHubResponse {
            lock.withLock { clientRequestIds.append(clientRequestId) }
            return try answer.get()
        }

        func finalize() {
            lock.withLock { finalizeCalls += 1 }
        }
    }
#endif

/// Answers the linked state in place of a reader, which cannot be built without
/// hardware, and stands in for the sheet the reader would present.
private final class StubLinkState: AccountLinking {
    private let lock = NSLock()
    private var result: Result<Bool, Error>
    private let linkResult: Result<Void, Error>
    private let acceptsOnPresent: Bool

    private(set) var linkAccountCalls = 0

    /// `acceptsOnPresent` makes the stub answer `true` after the sheet has been presented, which is
    /// what a real reader does once the merchant accepts. Left off, presenting changes no answer.
    init(
        _ result: Result<Bool, Error>,
        linkResult: Result<Void, Error> = .success(()),
        acceptsOnPresent: Bool = false
    ) {
        self.result = result
        self.linkResult = linkResult
        self.acceptsOnPresent = acceptsOnPresent
    }

    func isAccountLinked() async throws -> Bool {
        try lock.withLock { result }.get()
    }

    func linkAccount() async throws {
        lock.withLock { linkAccountCalls += 1 }
        if case let .failure(err) = linkResult {
            throw err
        }
        if acceptsOnPresent {
            lock.withLock { result = .success(true) }
        }
    }
}

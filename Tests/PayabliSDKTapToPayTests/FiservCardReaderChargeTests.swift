@testable import PayabliSDKTapToPay
import XCTest

#if canImport(PayabliCardReaderCore)
    import PayabliCardReaderCore

    @available(iOS 18.0, *)
    final class FiservCardReaderChargeTests: XCTestCase {
        /// Each charge carries a new id, as the uppercase text of a UUID, and its answer is read from the response.
        func testEachChargeCarriesANewUUIDAndReadsTheResponse() async throws {
            let response = try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#.utf8)
            )
            let stub = StubReaderCharging(answer: .success(response))
            let reader = FiservCardReader()
            reader.setReader(stub)
            let request = CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil)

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

        /// The answer's state is written by name from a closed set, never as the reader spelled it.
        func testTheAnswerLineNamesTheStateFromAClosedSet() async throws {
            let rows: [(json: String, line: String)] = [
                (#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#, "cardNetwork=<nil> state=CAPTURED"),
                (
                    #"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"4111111111111111"}}"#,
                    "cardNetwork=<nil> state=other"
                ),
                (#"{"gatewayResponse":{"transactionType":"CHARGE"}}"#, "cardNetwork=<nil> state=<nil>")
            ]
            for row in rows {
                let sink = LogLineSink()
                let reader = FiservCardReader(logger: sink.logger)
                reader.setReader(StubReaderCharging(answer: .success(try JSONDecoder().decode(
                    Models.CommerceHubResponse.self,
                    from: Data(row.json.utf8)
                ))))

                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))

                XCTAssertTrue(sink.lines.contains { $0.hasPrefix("[fiserv.charges] ← OK (") && $0.hasSuffix(row.line) }, "\(sink.lines)")
            }
        }

        /// The charge line names the currency the reader was armed in, from the credentials that armed it.
        func testTheChargeLineNamesTheCurrencyTheReaderIsArmedIn() async throws {
            let rows: [(code: String?, written: String)] = [
                ("USD", "currency=USD"), ("EUR", "currency=[unexpected]"), (nil, "currency=<nil>")
            ]
            for row in rows {
                let sink = LogLineSink()
                let reader = FiservCardReader(logger: sink.logger)
                let creds = row.code.map {
                    FiservCardReader.Credentials(
                        secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: $0,
                        merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
                        merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
                    )
                }
                reader.setReader(StubReaderCharging(answer: .success(try JSONDecoder().decode(
                    Models.CommerceHubResponse.self,
                    from: Data(#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#.utf8)
                ))), armedWith: creds)

                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))

                XCTAssertTrue(sink.lines.contains("[fiserv.charges] → amount=1 \(row.written) txn=<nil>"), "\(sink.lines)")
            }
        }

        /// A reader `prepareReader()` builds is the one a charge runs on, armed in the currency of its credentials.
        func testAPreparedReaderChargesInTheCurrencyOfItsCredentials() async throws {
            for (code, written) in [("USD", "currency=USD"), ("EUR", "currency=[unexpected]")] {
                let sink = LogLineSink()
                let reader = FiservCardReader(logger: sink.logger)
                let stub = StubPreparedReader(answer: try JSONDecoder().decode(
                    Models.CommerceHubResponse.self,
                    from: Data(#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#.utf8)
                ))
                reader.setCredentials(.init(
                    secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: code,
                    merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
                    merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
                ))
                reader.setChargingReaderFactory { _ in stub }

                try await reader.prepareReader { _ in }
                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))

                XCTAssertEqual(stub.charges, 1)
                XCTAssertTrue(sink.lines.contains("[fiserv.charges] → amount=1 \(written) txn=<nil>"), "\(sink.lines)")
            }
        }

        /// A second `prepareReader()` with other credentials arms the reader it builds in their currency.
        func testASecondPrepareReArmsInTheCurrencyOfItsCredentials() async throws {
            let sink = LogLineSink()
            let reader = FiservCardReader(logger: sink.logger)
            let stub = StubPreparedReader(answer: try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#.utf8)
            ))
            reader.setChargingReaderFactory { _ in stub }
            for code in ["USD", "EUR", "USD"] {
                reader.setCredentials(.init(
                    secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: code,
                    merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
                    merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
                ))
                try await reader.prepareReader { _ in }
                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))
            }

            let written = sink.lines.filter { $0.hasPrefix("[fiserv.charges] → ") }
            XCTAssertEqual(written, ["USD", "[unexpected]", "USD"].map { "[fiserv.charges] → amount=1 currency=\($0) txn=<nil>" })
        }

        /// A reader injected for setup alone is never charged on: a charge finds no reader.
        func testASetupOnlyReaderIsNotArmed() async throws {
            let reader = FiservCardReader(logger: LogLineSink().logger)
            let stub = StubPreparedReader(answer: try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"CAPTURED"}}"#.utf8)
            ))
            reader.setCredentials(.init(
                secretKey: "s", apiKey: "a", environment: .sandbox, currencyCode: "USD",
                merchantId: "m", appleTtpMerchantId: "t", merchantName: "n",
                merchantCategoryCode: "5999", terminalId: "t1", terminalProfileId: "p1"
            ))
            reader.setReaderFactory { _ in stub }

            try await reader.prepareReader { _ in }
            do {
                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))
                XCTFail("a setup-only reader was charged on")
            } catch let PayabliTTPError.readerSessionExpired(_, capture) {
                XCTAssertEqual(capture, .notCharged)
            }
            XCTAssertEqual(stub.charges, 0)
        }

        /// The state the answer line writes and the outcome the charge returns are read from one spelling.
        func testTheAnswerLineNamesTheStateTheOutcomeIsDecidedBy() async throws {
            let rows: [(state: String, written: String, outcome: CardReadOutcome)] = [
                ("AUTHORIZED", "AUTHORIZED", .approved), ("Captured", "CAPTURED", .approved),
                ("authorızed", "AUTHORIZED", .approved), ("declined", "DECLINED", .declined),
                ("AUTHORIZED ", "other", .indeterminate), ("AUTHOR_IZED", "other", .indeterminate),
                ("ＣＡＰＴＵＲＥＤ", "other", .indeterminate), ("VOIDED", "VOIDED", .indeterminate)
            ]
            for row in rows {
                let body = #"{"gatewayResponse":{"transactionType":"CHARGE","transactionState":"\#(row.state)"}}"#
                let response = try JSONDecoder().decode(Models.CommerceHubResponse.self, from: Data(body.utf8))
                let sink = LogLineSink()
                let reader = FiservCardReader(logger: sink.logger)
                reader.setReader(StubReaderCharging(answer: .success(response)))

                let result = try await reader.startReading(CardReadRequest(
                    amount: 1,
                    merchantTransactionId: "tx",
                    loggedTransactionId: nil
                ))

                let answers = sink.lines.filter { $0.hasPrefix("[fiserv.charges] ← OK") }
                XCTAssertEqual(answers.count, 1, "\(sink.lines)")
                XCTAssertTrue(answers.allSatisfy { $0.hasSuffix(" cardNetwork=<nil> state=\(row.written)") }, "\(answers)")
                XCTAssertEqual(result.outcome, row.outcome, row.state.debugDescription)
            }
        }

        /// The answer line names the card network the result carries, from a closed set.
        func testTheAnswerLineNamesTheCardNetworkTheResultCarries() {
            let rows: [(network: String?, written: String)] = [
                ("VISA", "cardNetwork=visa"), ("Master Card", "cardNetwork=mastercard"),
                ("4111111111111111", "cardNetwork=other"), (nil, "cardNetwork=<nil>")
            ]
            for row in rows {
                let result = CardReadResult(
                    provider: "fiserv", encryptedPayload: Data(), cardNetwork: row.network,
                    providerResponseJSON: Data("{}".utf8), providerState: "CAPTURED"
                )

                XCTAssertEqual(
                    FiservCardReader.answerLine(for: result, elapsedMs: 7).rendered,
                    "[fiserv.charges] ← OK (7ms) bytes=2 \(row.written) state=CAPTURED"
                )
            }
        }

        /// A declined cancel after a timed-out charge is a refused void, so the sale may have captured.
        func testADeclinedCancelInPlaceOfTheChargeIsNotADecline() async throws {
            let response = try JSONDecoder().decode(
                Models.CommerceHubResponse.self,
                from: Data(#"{"gatewayResponse":{"transactionType":"CANCEL","transactionState":"DECLINED"}}"#.utf8)
            )
            let reader = FiservCardReader()
            reader.setReader(StubReaderCharging(answer: .success(response)))

            let result = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))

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
                _ = try await reader.startReading(CardReadRequest(amount: 1, merchantTransactionId: "tx", loggedTransactionId: nil))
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
    }

    /// Sets up and charges in place of a reader, which needs hardware for both, and counts the charges.
    private final class StubPreparedReader: ReaderSetup, ReaderCharging {
        private let lock = NSLock()
        private let answer: Models.CommerceHubResponse
        private var chargeCount = 0

        var charges: Int {
            lock.withLock { chargeCount }
        }

        init(answer: Models.CommerceHubResponse) {
            self.answer = answer
        }

        func requestSessionToken(clientRequestId _: String) async throws {}

        func initializeSession(onReaderEvent _: @escaping @MainActor (TapToPayReaderEvent) -> Void) async throws {}

        func isAccountLinked() async throws -> Bool {
            true
        }

        func linkAccount() async throws {}

        func charges(
            clientRequestId _: String,
            amount _: Decimal,
            transactionType _: PaymentTransactionType,
            transactionDetailsRequest _: Models.TransactionDetailsRequest,
            referenceTransactionDetailsRequest _: Models.ReferenceTransactionDetailsRequest?,
            paymentTokenSourceRequest _: Models.PaymentTokenSourceRequest?
        ) async throws -> Models.CommerceHubResponse {
            lock.withLock { chargeCount += 1 }
            return answer
        }

        func finalize() {}
    }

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

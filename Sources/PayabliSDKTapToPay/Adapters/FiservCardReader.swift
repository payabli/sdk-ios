import Foundation
import PayabliSDKCore
#if canImport(PayabliCardReaderCore)
    internal import PayabliCardReaderCore
    import ProximityReader
#endif

/// A key of the reader credentials the configuration route sends, by the name it sends it under.
enum ReaderCredentialKey: String, CaseIterable, Sendable {
    case secretKey
    case apiKey
    case merchantId
    case terminalId
    case environment
    case currencyCode
    case appleTtpMerchantId
    case merchantName
    case merchantCategoryCode
    case terminalProfileId
}

private extension [String: String] {
    /// Reads a credential by its key.
    ///
    /// - Parameter key: the credential to read.
    /// - Returns: its value, or nil when the configuration has none.
    subscript(key: ReaderCredentialKey) -> String? {
        self[key.rawValue]
    }
}

/// `TapToPayProvider` adapter over the vendored `PayabliCardReaderCore`. `charges(amount:)` reads and charges
/// in one call, so `startReading` returns the processor response as `providerResponseJSON`, forwarded verbatim.
/// `/config` credentials live in RAM only, dropped once `buildReader` hands them over; a retry refetches them.
@available(iOS 18.0, *)
package final class FiservCardReader: TapToPayProvider, @unchecked Sendable {
    package static var providerId: String {
        "fiserv"
    }

    /// The environment a reader is armed against, by the names the configuration route sends.
    enum ReaderEnvironment: String, CaseIterable, Sendable {
        case production, sandbox
    }

    /// The one currency a reader is armed in.
    static let armedCurrency = PayabliCurrency.usd

    static let readerCurrency = armedCurrency.code

    /// `/config` `credentials` block — maps 1:1 to `FiservTTPConfig`.
    struct Credentials: Sendable {
        let secretKey: String
        let apiKey: String
        let environment: ReaderEnvironment
        let currencyCode: String
        let merchantId: String
        let appleTtpMerchantId: String
        let merchantName: String
        let merchantCategoryCode: String
        let terminalId: String
        let terminalProfileId: String

        init(
            secretKey: String,
            apiKey: String,
            environment: ReaderEnvironment,
            currencyCode: String,
            merchantId: String,
            appleTtpMerchantId: String,
            merchantName: String,
            merchantCategoryCode: String,
            terminalId: String,
            terminalProfileId: String
        ) {
            self.secretKey = secretKey
            self.apiKey = apiKey
            self.environment = environment
            self.currencyCode = currencyCode
            self.merchantId = merchantId
            self.appleTtpMerchantId = appleTtpMerchantId
            self.merchantName = merchantName
            self.merchantCategoryCode = merchantCategoryCode
            self.terminalId = terminalId
            self.terminalProfileId = terminalProfileId
        }
    }

    private let lock = NSLock()
    private var credentials: Credentials?
    private let logger: PayabliLogger

    #if canImport(PayabliCardReaderCore)
        private var reader: ReaderCharging?
        /// The currency `reader` was armed in, as a charge record names it.
        private var chargeCurrency: LoggedCurrency?
    #endif

    /// Set only by a test, so the linked, unlinked and platform-error answers are
    /// reachable without reader hardware. `prepareReader()` never assigns it, so
    /// the shipped path always asks the reader it built.
    private var injectedLinkStateSource: AccountLinking?

    /// Whatever `prepareReader()` last built, which in a shipped build is the vendored reader and
    /// in a test is the injected one. Held apart from `reader`, which is what `startReading()`
    /// charges on.
    private var preparedReader: ReaderSetup?

    /// Builds the reader `prepareReader()` drives. Set only by a test; `nil` in every shipped
    /// build, where the vendored reader is constructed instead.
    private var injectedReaderFactory: ((Credentials) throws -> ReaderSetup)?

    #if canImport(PayabliCardReaderCore)
        /// Builds the reader `prepareReader()` drives and charges on. Set only by a test; `nil` in every shipped build.
        private var injectedChargingReaderFactory: ((Credentials) throws -> ReaderSetup & ReaderCharging)?
    #endif

    /// Set only by a test, so the platform's own support answer is reachable without reader
    /// hardware. `checkEligibility()` never assigns it, so the shipped path always asks the platform.
    private var injectedPlatformSupport: Bool?

    /// Whatever the terms surface asks. Read under the lock by its caller.
    private var linkStateSource: AccountLinking? {
        if let injectedLinkStateSource {
            return injectedLinkStateSource
        }
        return preparedReader
    }

    /// Injects what the terms surface reads and presents. Tests only.
    ///
    /// - Parameter source: what serves the terms surface from now on, or `nil` to leave it to the prepared reader.
    func setLinkStateSource(_ source: AccountLinking?) {
        lock.lock()
        injectedLinkStateSource = source
        lock.unlock()
    }

    /// Injects the reader `prepareReader()` drives. Tests only.
    ///
    /// - Parameter make: builds the reader `prepareReader()` drives from the credentials, or `nil` to build the vendored one.
    func setReaderFactory(_ make: ((Credentials) throws -> ReaderSetup)?) {
        lock.lock()
        injectedReaderFactory = make
        lock.unlock()
    }

    #if canImport(PayabliCardReaderCore)
        /// Injects a reader `prepareReader()` drives and then charges on. Tests only.
        ///
        /// - Parameter make: builds that reader from the credentials, or `nil` to build the one ``setReaderFactory(_:)``
        ///   injects, which is never charged on, or else the vendored one.
        func setChargingReaderFactory(_ make: ((Credentials) throws -> ReaderSetup & ReaderCharging)?) {
            lock.withLock { injectedChargingReaderFactory = make }
        }

        /// Injects the reader `startReading()` charges on. Tests only.
        ///
        /// - Parameter charging: the reader to charge on, or `nil` for none.
        /// - Parameter creds: the credentials it stands armed with, or `nil` for none.
        func setReader(_ charging: ReaderCharging?, armedWith creds: Credentials? = nil) {
            lock.withLock { arm(charging, with: creds) }
        }

        /// Stores the reader `startReading()` charges on and the currency it is armed in. The caller holds the lock.
        ///
        /// - Parameter charging: the reader to charge on, or `nil` for none.
        /// - Parameter creds: the credentials it is armed with, or `nil` for none.
        private func arm(_ charging: ReaderCharging?, with creds: Credentials?) {
            reader = charging
            chargeCurrency = creds.map { Self.loggedCurrency(code: $0.currencyCode) }
        }
    #endif

    /// Injects the platform support answer `checkEligibility()` reads. Tests only.
    ///
    /// - Parameter supported: the answer to give instead of asking the platform, or `nil` to ask it.
    func setPlatformSupportSource(_ supported: Bool?) {
        lock.lock()
        injectedPlatformSupport = supported
        lock.unlock()
    }

    /// - Parameter logger: where the reader's setup and charges are logged.
    package init(logger: PayabliLogger = PayabliLogger(category: .taptopay)) {
        self.logger = logger
    }

    /// The record a charge opens with. It leaves out the invoice number, which is the merchant's own text, and the order id.
    ///
    /// - Parameter request: the charge being sent to the processor.
    /// - Parameter currency: the currency the reader is armed in, or nil when no reader is armed.
    /// - Returns: the amount as charged, the currency and the Payabli transaction id.
    static func chargeLine(for request: CardReadRequest, currency: LoggedCurrency?) -> PayabliLogMessage {
        let armed: PayabliLogMessage = currency.map { "\($0)" } ?? "<nil>"
        let transaction: PayabliLogMessage = request.loggedTransactionId.map { "\($0)" } ?? "txn=<nil>"
        return "[fiserv.charges] → amount=\(request.amount.roundedAsCharged) currency=\(armed) \(transaction)"
    }

    /// The record a charge's answer closes with. `CommerceHubResponse` carries `paymentTokens.tokenData` and the
    /// card's expiry, so the record gets the shape of the response.
    ///
    /// - Parameter result: the read result made from the answer.
    /// - Parameter elapsedMs: how long the charge took, in milliseconds.
    /// - Returns: the time, the response's size, and the card network and state as closed sets name them.
    static func answerLine(for result: CardReadResult, elapsedMs: Int) -> PayabliLogMessage {
        "[fiserv.charges] ← OK (\(elapsedMs)ms) bytes=\(result.providerResponseJSON?.count ?? 0) " +
            "cardNetwork=\(CardNetwork(parsing: result.cardNetwork)) state=\(ReaderTransactionState(parsing: result.providerState))"
    }

    /// Names the currency a reader is armed in.
    ///
    /// - Parameter code: the currency code the reader's configuration carries.
    /// - Returns: the currency whose code it is, or `.unexpected` when no currency here has that code.
    static func loggedCurrency(code: String) -> LoggedCurrency {
        PayabliCurrency.allCases.first { $0.code == code }?.logged ?? .unexpected
    }

    /// Injects `Credentials` directly. Facade path uses `configure(credentials:)`.
    ///
    /// - Parameter credentials: the credentials the adapter holds for the next `prepareReader()` run.
    func setCredentials(_ credentials: Credentials) {
        lock.lock()
        self.credentials = credentials
        lock.unlock()
    }

    /// What the adapter holds for the next `prepareReader()` run.
    ///
    /// - Returns: the stored credentials, or `nil` before any are stored and after `prepareReader()` has handed them over.
    func storedCredentials() -> Credentials? {
        lock.withLock { credentials }
    }

    // MARK: - TapToPayProvider

    /// Keys that must be present and non-empty in the `/config` dict.
    static let requiredCredentialKeys: [ReaderCredentialKey] = [
        .secretKey, .apiKey, .merchantId, .terminalId, .environment, .currencyCode
    ]

    /// Keys that fall back to safe defaults; `configure` logs a warning for
    /// each one missing.
    static let optionalCredentialKeys: [ReaderCredentialKey] = [
        .appleTtpMerchantId, .merchantName, .merchantCategoryCode, .terminalProfileId
    ]

    /// Validates the `/config` `providerCredentials` dict and stores it as `Credentials`.
    ///
    /// - Parameter raw: the credentials the configuration route returned.
    /// - Throws: `readerCredentialsUnusable` when a required key is absent, empty or whitespace, or names an
    ///   environment or a currency the reader is not armed in. The error names no key; the key names go to the log.
    package func configure(credentials raw: [String: String]) throws {
        let missing = Self.requiredCredentialKeys.filter { Self.trimmed(raw[$0]).isEmpty }
        guard missing.isEmpty else {
            logger.warning("[fiserv.configure] required credentials blank: \(missing)")
            throw PayabliTTPError.readerCredentialsUnusable
        }
        guard let environment = ReaderEnvironment(rawValue: Self.trimmed(raw[.environment]).lowercased()) else {
            logger.warning("[fiserv.configure] environment is not one the reader knows")
            throw PayabliTTPError.readerCredentialsUnusable
        }
        guard Self.trimmed(raw[.currencyCode]).uppercased() == Self.readerCurrency else {
            logger.warning("[fiserv.configure] currencyCode is not one the reader is armed in")
            throw PayabliTTPError.readerCredentialsUnusable
        }

        let missingOptional = Self.optionalCredentialKeys.filter { raw[$0]?.isEmpty != false }
        if !missingOptional.isEmpty {
            logger.warning(
                "[fiserv.configure] optional credentials missing, using defaults: \(missingOptional)"
            )
        }

        setCredentials(
            Credentials(
                secretKey: Self.trimmed(raw[.secretKey]),
                apiKey: Self.trimmed(raw[.apiKey]),
                environment: environment,
                currencyCode: Self.readerCurrency,
                merchantId: Self.trimmed(raw[.merchantId]),
                appleTtpMerchantId: raw[.appleTtpMerchantId] ?? "",
                merchantName: raw[.merchantName] ?? "",
                merchantCategoryCode: raw[.merchantCategoryCode] ?? "",
                terminalId: Self.trimmed(raw[.terminalId]),
                terminalProfileId: raw[.terminalProfileId] ?? ""
            )
        )
    }

    private static func trimmed(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Whether an OS version can run Tap to Pay.
    ///
    /// - Parameter version: The OS version to check.
    /// - Returns: `true` for iOS 18.0 or later.
    static func supportsTapToPay(_ version: OperatingSystemVersion) -> Bool {
        (version.majorVersion, version.minorVersion) >= (18, 0)
    }

    /// Platform and `PaymentCardReader` check, run before `/config`, so it needs no credentials. It checks
    /// the OS too, because an Objective-C caller below 18.0 gets only a compiler warning.
    ///
    /// - Returns: whether this device is eligible to read cards, as success or the refusal naming why it is not.
    package func checkEligibility() async -> Result<Void, PayabliTTPError> {
        #if canImport(PayabliCardReaderCore)
            guard Self.supportsTapToPay(ProcessInfo.processInfo.operatingSystemVersion) else {
                return .failure(.readerOSVersionNotSupported())
            }
            guard lock.withLock({ injectedPlatformSupport }) ?? PaymentCardReader.isSupported else {
                return .failure(.readerHardwareUnsupported)
            }
            return .success(())
        #else
            return .failure(.readerSetupFailed(reason: "Tap to Pay is iOS-only"))
        #endif
    }

    package func prepareReader(onReaderEvent: @escaping @MainActor @Sendable (TapToPayReaderEvent) -> Void) async throws {
        #if canImport(PayabliCardReaderCore)
            let creds = try requireCredentials()
            let (newReader, charging) = try readerMaker()(creds)

            // Credentials now live inside `newReader`, so this copy is dropped: they're held at runtime only.
            // A charge runs on the reader just built, armed in the currency of its credentials.
            lock.withLock {
                preparedReader = newReader
                credentials = nil
                if let charging {
                    arm(charging, with: creds)
                }
            }

            logger.info("[fiserv.prepare] → requesting session")
            do {
                try await newReader.requestSessionToken(clientRequestId: UUID().uuidString)

                do {
                    try await newReader.initializeSession(onReaderEvent: onReaderEvent)
                } catch {
                    // The platform names this refusal, and the card-reader component keeps its
                    // error, so every other failure passes through as itself.
                    guard case .accountNotLinked? =
                        Self.platformError(behind: error) as? PaymentCardReaderError
                    else { throw error }
                    logger.info("[fiserv.prepare] ← terms not accepted; reader kept")
                    throw PayabliTTPError.termsNotAccepted
                }

                logger.info("[fiserv.prepare] ← reader ready")
            } catch PayabliTTPError.termsNotAccepted {
                // The one setup failure that leaves the reader in use, and it has to: the reader holds
                // the session token presenting the sheet needs, and it is what answers whether the
                // merchant has accepted afterwards. Clearing it would leave a host holding a failure it
                // has no way to act on.
                throw PayabliTTPError.termsNotAccepted
            } catch {
                clearAllState()
                throw Self.mapError(error) { .readerUnavailable(reason: $0) }
            }
        #else
            throw PayabliTTPError.readerSetupFailed(reason: "Tap to Pay is iOS-only")
        #endif
    }

    package func areTermsAccepted() async throws -> Bool {
        #if canImport(PayabliCardReaderCore)
            // Scoped rather than `lock()`/`unlock()`, which the neighbours use and
            // which is an error under the Swift 6 language mode from an async context.
            let source = lock.withLock { linkStateSource }
            guard let source else {
                throw PayabliTTPError.guardFailed(reason: "Reader not prepared")
            }

            do {
                return try await source.isAccountLinked()
            } catch {
                throw Self.mapError(error) { .readerUnavailable(reason: $0) }
            }
        #else
            throw PayabliTTPError.readerSetupFailed(reason: "Tap to Pay is iOS-only")
        #endif
    }

    package func presentTerms() async throws {
        #if canImport(PayabliCardReaderCore)
            // Same reader the answer comes from, and the same reason for the scoped read as above.
            let source = lock.withLock { linkStateSource }
            guard let source else {
                throw PayabliTTPError.guardFailed(reason: "Reader not prepared")
            }

            do {
                try await source.linkAccount()
            } catch {
                throw Self.mapError(error) { .readerUnavailable(reason: $0) }
            }
        #else
            throw PayabliTTPError.readerSetupFailed(reason: "Tap to Pay is iOS-only")
        #endif
    }

    package func startReading(_ request: CardReadRequest) async throws -> CardReadResult {
        #if canImport(PayabliCardReaderCore)
            lock.lock()
            let activeReader = reader
            let currency = chargeCurrency
            lock.unlock()
            guard let reader = activeReader else {
                // A charge starts only from a ready session, so no reader here means that session ended, not a fault.
                throw PayabliTTPError.readerSessionExpired(capture: .notCharged)
            }

            let amount = request.amount.roundedAsCharged
            let details = Models.TransactionDetailsRequest(
                merchantTransactionId: request.merchantTransactionId,
                merchantOrderId: request.merchantOrderId ?? request.merchantTransactionId,
                merchantInvoiceNumber: request.merchantInvoiceNumber,
                captureFlag: true,
                createToken: false
            )

            logger.info(Self.chargeLine(for: request, currency: currency))

            let started = Date()
            let response: Models.CommerceHubResponse
            do {
                response = try await reader.charges(
                    clientRequestId: UUID().uuidString,
                    amount: amount,
                    transactionType: .sale,
                    transactionDetailsRequest: details,
                    referenceTransactionDetailsRequest: nil,
                    paymentTokenSourceRequest: nil
                )
            } catch {
                throw Self.mapReadError(error)
            }

            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            let result = try Self.readResult(from: response)
            logger.info(Self.answerLine(for: result, elapsedMs: elapsedMs))
            return result
        #else
            throw PayabliTTPError.nfcFailed(reason: "Tap to Pay is iOS-only")
        #endif
    }

    /// A held device auth and a settled sale are both approvals. Anything the gateway has not named as one
    /// or the other, a missing state included, is neither. A charge's outcome and its answer line read the state
    /// through one parse; an answer to another request is indeterminate whatever state its line names.
    ///
    /// - Parameter state: the gateway's transaction state, as the provider response carried it.
    /// - Returns: the outcome the state names, `indeterminate` where it names none.
    static func outcome(ofGatewayState state: String?) -> CardReadOutcome {
        switch ReaderTransactionState(parsing: state) {
        case .authorized, .captured:
            .approved
        case .declined:
            .declined
        case .voided, .waiting, .other, .absent:
            .indeterminate
        }
    }

    package func cancelReading() async {
        logger.info("[fiserv.cancel] clearing reader state")
        clearAllState()
    }

    package func cleanUp() async {
        logger.info("[fiserv.cleanup] clearing reader state")
        clearAllState()
    }

    // MARK: - Private

    /// Releases the reader and clears `self.credentials`. After this the
    /// adapter requires a full `configure()` + `prepareReader()` cycle.
    /// Synchronous so the lock is safe from `async` callers.
    private func clearAllState() {
        lock.lock()
        #if canImport(PayabliCardReaderCore)
            reader?.finalize()
            reader = nil
            chargeCurrency = nil
        #endif
        preparedReader = nil
        credentials = nil
        lock.unlock()
    }

    #if canImport(PayabliCardReaderCore)
        private func requireCredentials() throws -> Credentials {
            lock.lock()
            defer { lock.unlock() }
            guard let creds = credentials else {
                throw PayabliTTPError.guardFailed(reason: "Missing provider credentials")
            }
            return creds
        }

        static func vendorEnvironment(_ environment: ReaderEnvironment) -> FiservTTPEnvironment {
            switch environment {
            case .production: .Production
            case .sandbox: .Sandbox
            }
        }

        /// Builds a fresh `FiservTTPCardReader` (vendored from PayabliCardReaderCore).
        /// Tears down the previous instance first — Apple's `PaymentCardReader`
        /// allows only one per process.
        ///
        /// - Parameter creds: the credentials the reader is built with, as its vendor configuration.
        /// - Returns: the new reader.
        /// Chooses how `prepareReader()` builds its reader.
        ///
        /// - Returns: a function from the credentials to the reader and the reader a charge runs on, which is that same
        ///   reader unless a test injected one through ``setReaderFactory(_:)`` alone, which nothing charges on.
        private func readerMaker() -> (Credentials) throws -> (setup: ReaderSetup, charging: ReaderCharging?) {
            let (setupOnly, injectedCharging) = lock.withLock { (injectedReaderFactory, injectedChargingReaderFactory) }
            if let setupOnly, injectedCharging == nil {
                return { (try setupOnly($0), nil) }
            }
            let make = injectedCharging ?? { try self.buildReader(credentials: $0) }
            return { creds in
                let made = try make(creds)
                return (made, made)
            }
        }

        private func buildReader(credentials creds: Credentials) throws -> FiservTTPCardReader {
            lock.lock()
            reader?.finalize()
            reader = nil
            chargeCurrency = nil
            lock.unlock()

            let config = FiservTTPConfig(
                secretKey: creds.secretKey,
                apiKey: creds.apiKey,
                environment: Self.vendorEnvironment(creds.environment),
                currencyCode: creds.currencyCode,
                merchantId: creds.merchantId,
                appleTtpMerchantId: creds.appleTtpMerchantId,
                merchantName: creds.merchantName,
                merchantCategoryCode: creds.merchantCategoryCode,
                terminalId: creds.terminalId,
                terminalProfileId: creds.terminalProfileId
            )

            return FiservTTPCardReader(configuration: config)
        }

        private static func encode(_ value: some Encodable) throws -> Data {
            do {
                return try JSONEncoder().encode(value)
            } catch {
                throw PayabliTTPError.nfcFailed(
                    reason: "Failed to encode provider response: \(error.localizedDescription)"
                )
            }
        }

        /// Reads the reader's answer to a charge. Only an answer whose type is the charge's own names the charge's
        /// outcome. Any other answer, such as the cancel the reader sends after a timed-out charge, names none
        /// whatever its state: a declined cancel is a refused void, and the sale may have captured.
        ///
        /// - Parameter response: the reader's answer, the charge's or another transaction's.
        /// - Returns: the read result, with the response forwarded as it came.
        static func readResult(from response: Models.CommerceHubResponse) throws -> CardReadResult {
            let responseJSON = try encode(response)
            let state = response.gatewayResponse?.transactionState
            let isChargesOwn = response.gatewayResponse?.transactionType?.uppercased() == "CHARGE"
            return CardReadResult(
                provider: providerId,
                encryptedPayload: Data(),
                cardNetwork: extractCardNetwork(from: responseJSON),
                providerMetadata: [:],
                providerResponseJSON: responseJSON,
                outcome: isChargesOwn ? outcome(ofGatewayState: state) : .indeterminate,
                providerState: state
            )
        }

        /// Pulls `card.brand` out of the CommerceHub response for
        /// `CardReadResult.cardNetwork`. Tolerates minor schema drift.
        ///
        /// - Parameter json: the whole provider response, as the JSON `providerResponseJSON` carries.
        /// - Returns: the card's brand, or `nil` where the response names none.
        private static func extractCardNetwork(from json: Data) -> String? {
            guard
                let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
            else { return nil }
            if let pm = (obj["source"] as? [String: Any]) ?? (obj["paymentSources"] as? [String: Any]) {
                if let brand = pm["brand"] as? String {
                    return brand
                }
                if let card = pm["card"] as? [String: Any], let brand = card["brand"] as? String {
                    return brand
                }
            }
            return nil
        }
    #endif
}

@available(iOS 18.0, *)
extension FiservCardReader.Credentials: CustomStringConvertible, CustomReflectable {
    /// The environment only. The keys, and the merchant's and terminal's identifiers, are left out, because this type
    /// reaches assertion failures and crash reports without passing the logger.
    var description: String {
        "Credentials(environment: \(environment.rawValue))"
    }

    /// What `dump` and a debugger show: the environment only.
    var customMirror: Mirror {
        Mirror(self, children: ["environment": environment.rawValue], displayStyle: .struct)
    }
}

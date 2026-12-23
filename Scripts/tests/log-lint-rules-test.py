#!/usr/bin/env python3
"""Test the logging rules in .swiftlint.yml. `os_log_privacy_outside_sink` names a `.public` privacy anywhere in
`Sources/` but the sink, in each spelling, and nothing else. `log_vocabulary_outside_its_files` names
`PayabliLoggable`, `logDescription` and `appendInterpolation` anywhere in `Sources/` but the three files that declare
what may be logged, whatever comes before or after the name. The literal, stored-description and interpolation
rules each refuse what they name and allow the spellings the SDK uses.

Each case puts one file at its path, under a folder of its own, beside a copy of the configuration. One SwiftLint run
of the cases' rules lints them all, and a case reads only its own rule's violations in its own file. With `--mutate`,
each edit below breaks a rule and needs a case to fail.

    python3 Scripts/tests/log-lint-rules-test.py [--mutate]
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

CONFIG = Path(__file__).resolve().parents[2] / ".swiftlint.yml"
PRIVACY = "os_log_privacy_outside_sink"
VOCABULARY = "log_vocabulary_outside_its_files"
SOURCE = "Sources/PayabliSDKPayIn/Probe.swift"
SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
VOCABULARY_FILES = ("Sources/PayabliSDKCore/Logging/PayabliLogMessage.swift",
                    "Sources/PayabliSDKCore/Models/PayabliError.swift",
                    "Sources/PayabliSDKTapToPay/LoggableVocabularies.swift")


@dataclass(frozen=True)
class Case:
    label: str
    text: str
    path: str = SOURCE
    refused: bool = True
    rule: str = PRIVACY


def logged(argument: str) -> str:
    return f'import os\n\nfunc f(_ count: Int) {{\n    Logger().info("\\({argument})")\n}}\n'


CASES = [
    Case("refuses .public", logged("count, privacy: .public")),
    Case("refuses .public with no spaces", logged("count,privacy:.public")),
    Case("refuses .public with a space before the colon", logged("count, privacy : .public")),
    Case("refuses OSLogPrivacy.public", logged("count, privacy: OSLogPrivacy.public")),
    Case("refuses os.OSLogPrivacy.public", logged("count, privacy: os.OSLogPrivacy.public")),
    Case("refuses .public with an argument", logged("count, privacy: .public(mask: .hash)")),
    Case("refuses %{public} in an os_log format",
         'import os\n\nfunc f(_ count: Int) {\n    os_log("%{public}d", count)\n}\n'),
    Case("refuses .public after a comment", logged("count, privacy: /* why */ .public")),
    Case("refuses .public on the next line", logged("count, privacy: OSLogPrivacy\n        .public")),
    Case("refuses %{public} with a mask",
         'import os\n\nfunc f(_ count: Int) {\n    os_log("%{public, mask.hash}d", count)\n}\n'),
    Case("refuses %{ public }", 'import os\n\nfunc f(_ count: Int) {\n    os_log("%{ public }d", count)\n}\n'),
    Case("refuses .public in a file beside the sink", logged("count, privacy: .public"),
         "Sources/PayabliSDKCore/Logging/PayabliLogger.swift"),
    Case("allows .public in the sink", logged("count, privacy: .public"), SINK, False),
    Case("allows .private", logged("count, privacy: .private"), refused=False),
    Case("allows a longer name than .public", logged("count, privacy: .publicKey"), refused=False),
    Case("allows .public outside Sources", logged("count, privacy: .public"), "Tests/PayabliSDKPayInTests/Probe.swift",
         False),
]

CORE = "import PayabliSDKCore\n\n"
EVERY_NAME = (CORE + "extension Amount: PayabliLoggable {\n    package var logDescription: String { \"1\" }\n}\n"
              "extension PayabliLogMessage.StringInterpolation {\n"
              "    package mutating func appendInterpolation(_ value: Amount) {}\n}\n")


def vocabulary(label: str, text: str, path: str = SOURCE, refused: bool = True) -> Case:
    return Case(label, text, path, refused, VOCABULARY)


CASES += [
    vocabulary("refuses a conformance", CORE + "extension Amount: PayabliLoggable {}\n"),
    vocabulary("refuses a conditional conformance, as a review spelled it",
               CORE + "extension Optional: PayabliLoggable where Wrapped == String { "
               'package var logDescription: String { self ?? "" } }\n'),
    vocabulary("refuses a conformance last on its line", CORE + "extension Amount: PayabliLoggable\n{}\n"),
    vocabulary("refuses a conformance through a composition",
               CORE + "typealias Both = PayabliLoggable & Sendable\n"),
    vocabulary("refuses a generic constraint", CORE + "func f<T: PayabliLoggable>(_ value: T) {}\n"),
    vocabulary("refuses an opaque parameter", CORE + "func f(_ value: some PayabliLoggable) {}\n"),
    vocabulary("refuses the module-qualified name", CORE + "extension Amount: PayabliSDKCore.PayabliLoggable {}\n"),
    vocabulary("refuses a name in backticks", CORE + "extension Amount: `PayabliLoggable` {}\n"),
    vocabulary("refuses a protocol extension",
               CORE + "extension PayabliLoggable where Self: StringProtocol {}\n"),
    vocabulary("refuses a logDescription", "struct Card {\n    var logDescription: String { \"4111\" }\n}\n"),
    vocabulary("refuses a logDescription in backticks",
               "struct Card {\n    var `logDescription`: String { \"4111\" }\n}\n"),
    vocabulary("refuses an interpolation", CORE + "extension PayabliLogMessage.StringInterpolation {\n"
               "    mutating func appendInterpolation(raw value: String) {}\n}\n"),
    vocabulary("refuses an interpolation in backticks", CORE + "extension PayabliLogMessage.StringInterpolation {\n"
               "    mutating func `appendInterpolation`(raw value: String) {}\n}\n"),
    vocabulary("refuses an interpolation after a comment", CORE + "extension PayabliLogMessage.StringInterpolation {\n"
               "    mutating func /* raw */ appendInterpolation(raw value: String) {}\n}\n"),
    vocabulary("refuses an interpolation on the next line", CORE + "extension PayabliLogMessage.StringInterpolation {\n"
               "    mutating func\n        appendInterpolation(raw value: String) {}\n}\n"),
    vocabulary("refuses a vocabulary file's name in another target", EVERY_NAME,
               "Sources/PayabliSDKPayIn/PayabliLogMessage.swift"),
    vocabulary("refuses a vocabulary file's path under another folder", EVERY_NAME,
               "Sources/PayabliSDKPayIn/PayabliSDKCore/Models/PayabliError.swift"),
    vocabulary("refuses a longer file name than a vocabulary file's", EVERY_NAME,
               "Sources/PayabliSDKTapToPay/LoggableVocabulariesExtra.swift"),
    *(vocabulary(f"allows every name in {path.rsplit('/', 1)[1]}", EVERY_NAME, path, False)
      for path in VOCABULARY_FILES),
    vocabulary("allows every name outside Sources", EVERY_NAME, "Tests/PayabliSDKCoreTests/Probe.swift", False),
    vocabulary("allows a name that ends with a vocabulary name", 'let catalogDescription = ""\n', refused=False),
    vocabulary("allows a name that starts with a vocabulary name", "let logDescriptionWidth = 0\n", refused=False),
]

LITERAL = "log_literal_not_static"
STORED = "log_description_stored"
INTERPOLATION = "log_interpolation_of_text"
CREDENTIAL = "reader_credential_read_by_text"
PAYLOAD = "log_description_binds_payload"
SENSITIVE = "sensitive_field_in_log"
INTERPOLATED = "sensitive_field_interpolated"
NEW_NAMES = ("securityCode", "fullName", "city", "address", "country", "billingState", "shippingState")
# Names a field starts with, added after the interpolation rule.
FIELD_NAMES = ("sensitiveDigits", "cardcvv", "expiry", "cardexp", "methodReferenceId", "customerVaultId", "secret",
               "hardwareId", "cardzip", "postalCode")
# Whole words, read inside an interpolation only, each also as a plural and before a capitalised part.
WORDS = ("token", "assertion", "attestation", "challenge", "credential", "creds", "account", "number", "holder", "pan",
         "routing", "digit", "jws", "jwt", "bearer", "password", "passcode", "otp", "nonce", "cookie", "authorization",
         "header", "privateKey", "expMonth", "expYear", "cvc")
# What the bearer's provider is not: a call of it, and a longer name holding what it returned.
CALLED = ("try await tokenProvider()", "tokenProvider?()", "tokenProvider!()", "tokenProvider ()",
          "tokenProviderResult", "accessTokenProvider()", "headers", 'request.headers["Authorization"]', "cookies",
          "JWT", "expMonths", "(tokenProvider)()", "((accessTokenProvider))()", "tokenProvider.callAsFunction()",
          "accessTokenProvider . callAsFunction()")
PROVIDER = r"(?!Provider(?![\w(?!]|[\s)]*\(|\s*\.\s*callAsFunction))"
# Spellings each rule must report, one per probe.
PROBES = ("refreshToken", 'token ?? ""', "token!", "token.value", "token.prefix(8)", "token, privacy: .private",
          "expiry", "wireExpiry", "submittedExpiry", "wire.cardexp", "wire.cardcvv", "wire.cardzip", "postalCode",
          "billingPostalCode", "assertion", "attestation", "clientSecret", "pan", "routing", "holder", "challenge",
          "credentials", "account", "number")
WORD_START = "(?:(?<![A-Za-z])|(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]))"
# A word's plural, a word before a capitalised part, an acronym before a word, and the costs those carry.
SUFFIXES = ("tokens", "refreshTokens", "tokenValue", "attestationObject", "assertionData", "assertions", "panLast4",
            "panDigits", "accountLast4", "JWTToken", "DPoPToken", "rawJWSAssertion", "URLToken", "credentials",
            "digits", "attemptNumber", "lineNumber", "PinnedTokenRefusal.x", "accountType")
# Each interpolation an earlier scan stopped short of: a nested call, a subscript with a string key, a raw string.
SCANNED = ('"\\(String(describing: x).token)"', '"\\(dict["a"].token)"', '#"v=\\#(token)"#',
           '"\\(String(describing: token))"')
# Names holding a word that does not start it, or start a capitalised part of it.
INNER = ("panel", "numbered", "tokenizer", "spanned", "placeholder", "timespan", "lifespan", "JAPAN")
READER = "Sources/PayabliSDKTapToPay/Adapters/FiservCardReader.swift"
LOGGING = "Sources/PayabliSDKCore/Logging/Probe.swift"
TESTS = "Tests/PayabliSDKCoreTests/Probe.swift"


def described(*cases: str, after: str = "") -> str:
    body = "".join(f"        {line}\n" for line in cases)
    return (f"extension State: PayabliLoggable {{\n    package var logDescription: String {{\n        switch self {{\n"
            f"{body}        }}\n    }}\n{after}}}\n")


def interpolation(signature: str) -> str:
    return (f"extension PayabliLogMessage.StringInterpolation {{\n"
            f"    mutating func appendInterpolation{signature} {{}}\n}}\n")


CASES += [
    *(Case(f"refuses {text.strip()}", text, LOGGING, rule=LITERAL) for text in (
        "init(stringLiteral value: String) {}\n",
        "init(unicodeScalarLiteral value: String) {}\n",
        "init(extendedGraphemeClusterLiteral value: String) {}\n",
        "init(stringLiteral value: Swift.String) {}\n",
        "mutating func appendLiteral(_ text: String) {}\n",
        "typealias StringLiteralType = String\n",
        "typealias UnicodeScalarLiteralType = String\n",
        "typealias ExtendedGraphemeClusterLiteralType = String\n",
        "private let literal: String\n",
        "init(_ value: String) {}\n",
    )),
    *(Case(f"allows {text.strip()}", text, LOGGING, False, LITERAL) for text in (
        "init(stringLiteral value: StaticString) {}\n",
        "mutating func appendLiteral(_ text: StaticString) {}\n",
        "typealias StringLiteralType = StaticString\n",
        "private let literal: StaticString\n",
    )),
    Case("allows a String literal type outside the logging folder", "init(stringLiteral value: String) {}\n",
         refused=False, rule=LITERAL),
    *(Case(f"refuses {label}", text, rule=STORED) for label, text in (
        ("a let", 'let logDescription = "x"\n'),
        ("a typed let", "let logDescription: String\n"),
        ("a var with a value", 'var logDescription = "x"\n'),
        ("a typed var with a value", 'var logDescription: String = "x"\n'),
        ("a typed var set by a closure", 'var logDescription: String = { "x" }()\n'),
        ("a typed var with no value", "var logDescription: String\n"),
        ("a var observed with didSet", "var logDescription: String {\n    didSet {}\n}\n"),
        ("a var observed with willSet", "var logDescription: String { willSet {} }\n"),
        ("a backticked let", 'let `logDescription` = "x"\n'),
        ("a backticked var", 'var `logDescription`: String = "x"\n'),
    )),
    Case("allows a computed logDescription", 'var logDescription: String { "x" }\n', refused=False, rule=STORED),
    Case("allows a computed logDescription across lines", 'package var logDescription: String {\n    "x"\n}\n',
         refused=False, rule=STORED),
    Case("allows a stored logDescription outside Sources", 'let logDescription = "x"\n', TESTS, False, STORED),
    *(Case(f"refuses appendInterpolation{signature}", interpolation(signature), rule=INTERPOLATION)
      for signature in ("(_ value: String)", "(raw value: String)", "<T>(_ value: T)",
                        "(_ value: some CustomStringConvertible)", "(_ value: Int, extra: String)",
                        "(identifier value: String)", "(identifier value: String?)", "(_ values: [String])",
                        "(_ value: Int) throws", "(_ value: Int8)", "(_ message: String)",
                        "(_ message: PayabliLogMessage, extra: String)")),
    Case("refuses a backticked appendInterpolation",
         "extension PayabliLogMessage.StringInterpolation {\n    mutating func `appendInterpolation`(_ value: String) {}\n}\n",
         rule=INTERPOLATION),
    Case("allows a backticked vetted appendInterpolation",
         "extension PayabliLogMessage.StringInterpolation {\n    mutating func `appendInterpolation`(_ value: Int) {}\n}\n",
         refused=False, rule=INTERPOLATION),
    Case("allows a longer name", "func appendInterpolationHelper(_ value: String) {}\n", refused=False,
         rule=INTERPOLATION),
    *(Case(f"allows appendInterpolation{signature}", interpolation(signature), refused=False, rule=INTERPOLATION)
      for signature in ("(_ value: Int)", "(_ value: Int?)", "(_ value: Double)", "(_ value: Decimal)",
                        "(_ value: Bool)", "(_ value: some PayabliLoggable)", "(_ values: [some PayabliLoggable])",
                        "(_ message: PayabliLogMessage)")),
    Case("allows any interpolation outside Sources", interpolation("(_ value: String)"), TESTS, False, INTERPOLATION),
    *(Case(f"refuses {text.strip()}", text, READER, rule=CREDENTIAL) for text in (
        'let key = raw["apiKey"]\n', 'let key = raw [ "apiKey" ]\n', "let key = raw[name]\n",
        "let key = raw[$0.rawValue]\n", "let key = raw[.apiKey.rawValue]\n",
    )),
    *(Case(f"allows {text.strip()}", text, READER, False, CREDENTIAL) for text in (
        "let key = raw[.apiKey]\n", "let key = raw[ .apiKey ]\n", "let keys = keys.filter { raw[$0] == nil }\n",
        'let key = draw["apiKey"]\n',
    )),
    *(Case(f"refuses {label}", text, VOCABULARY_FILES[2], rule=PAYLOAD) for label, text in (
        ("case let", described('case .idle: "idle"', "case let .pending(id): id")),
        ("case var", described("case var .pending(id): id")),
        ("a let inside the case", described("case .pending(let id): id")),
        ("a labelled let inside the case", described("case .pending(activationId: let id): id")),
        ("a var inside the case", described("case .pending(var id): id")),
        ("a let after a wildcard", described("case .both(_, let id): id")),
        ("if case let", "extension State: PayabliLoggable {\n    var logDescription: String {\n"
                        '        if case let .pending(id) = self { return id }\n        return "x"\n    }\n}\n'),
        ("a binding past a nested brace", described('case .idle: { "idle" }()', "case let .pending(id): id")),
        ("a binding in a nested type's logDescription",
         "enum Outer {\n    enum State: PayabliLoggable {\n        var logDescription: String {\n"
         "            switch self {\n            case let .pending(id): id\n            }\n        }\n    }\n}\n"),
    )),
    *(Case(f"allows {label}", text, VOCABULARY_FILES[2], False, PAYLOAD) for label, text in (
        ("a case with no payload", described('case .idle: "idle"', 'case .pending: "pending"')),
        ("a wildcard payload", described('case .pending(_): "pending"')),
        ("a binding in another member after it", described('case .pending: "pending"',
                                                           after="    var inner: String {\n        switch self {\n"
                                                                 "        case let .pending(id): id\n        }\n"
                                                                 "    }\n")),
        ("a binding in another member before it", "enum State {\n    var inner: String {\n        switch self {\n"
                                                   "        case let .pending(id): id\n        }\n    }\n"
                                                   '    var logDescription: String { "s" }\n}\n'),
    )),
    *(Case(f"refuses {label}", text, rule=SENSITIVE) for label, text in (
        *((name, f'logger.info("v=\\({name})")\n') for name in NEW_NAMES + FIELD_NAMES + WORDS),
        *((f"{name} outside an interpolation", f"logger.info(message({name}))\n") for name in NEW_NAMES + FIELD_NAMES),
        *((f"the probe {probe}", f'logger.info("v=\\({probe})")\n') for probe in PROBES),
        *((f"the spelling {name}", f'logger.info("v=\\({name})")\n') for name in SUFFIXES),
        *((f"the call or name {name}", f'logger.info("v=\\({name})")\n') for name in CALLED),
        ("the access token's provider called outside an interpolation", "logger.info(message(accessTokenProvider()))\n"),
        *((f"the interpolation {text}", f"logger.info({text})\n") for text in SCANNED),
        ("a word ending a longer name", 'logger.info("v=\\(checkNumber)")\n'),
        ("a field in any case", 'logger.info("v=\\(CVV) \\(Email)")\n'),
        ("a field ending a longer name", 'logger.info("v=\\(customer.billingEmail)")\n'),
        ("a field starting a longer name", 'logger.info("v=\\(emails)")\n'),
        ("a count of a field, an accepted false positive", 'logger.info("v=\\(emailCount)")\n'),
        ("a capitalised field inside a name", 'logger.info("v=\\(billingCity)")\n'),
        ("a phone inside a name", 'logger.info("v=\\(customerPhone)")\n'),
        ("an address inside a name", 'logger.info("v=\\(shippingAddress)")\n'),
        ("a field after a line that ends in a bare parenthesis",
         'logger.info(\n    message(count)\n        + "\\(cvv)"\n)\n'),
        ("a field after a nested call's closing line",
         'logger.info(\n    message(\n        count\n    )\n        + "\\(cvv)"\n)\n'),
        ("a field in an indented call after a bare parenthesis",
         '    logger.info(\n        message(count)\n            + "\\(cvv)"\n    )\n'),
        ("a field past an interpolation in a call opened on its first line",
         'logger.info("v=\\(count)" +\n    "\\(cvv)")\n'),
        ("a field in a plural", 'logger.info("v=\\(deviceIds) \\(zipcode)")\n'),
        ("a field on a later line of the call", 'logger.info(\n    "a " +\n        "v=\\(cardNumber)"\n)\n'),
        ("a field past an interpolation that ends a line", 'logger.info(\n    "v=\\(count)"\n        + "\\(cvv)"\n)\n'),
        ("the bearer ending an interpolation", 'logger.info("v=\\(response.token)")\n'),
        ("the bearer with a privacy", 'logger.info("v=\\(token, privacy: .private)")\n'),
        ("the general log method", 'logger.log(level: .info, "v=\\(address)")\n'),
    )),
    *(Case(f"allows {label}", text, rule=SENSITIVE, refused=False) for label, text in (
        ("a token word in the text", 'logger.info("Access token refreshed")\n'),
        ("a word in the text", 'logger.info("Attestation stored: no assertion, credentials, challenge or number")\n'),
        *((f"the name {name}", f'logger.info("v=\\({name})")\n') for name in INNER),
        ("a word in the text after an interpolation", 'logger.info("v=\\(count) token refreshed")\n'),
        ("the token provider", 'logger.info("v=\\(accessTokenProvider) \\(tokenProvider)")\n'),
        ("the token provider described", 'logger.info("v=\\(String(describing: tokenProvider))")\n'),
        ("a reader state", 'logger.info("state=\\(ReaderTransactionState(parsing: x))")\n'),
        ("a field in the statement after the call", 'logger.info("attested")\nreturn Result(keyId: keyId)\n'),
        ("a field after a multi-line call", 'logger.info(\n    "a"\n)\nreturn deviceId\n'),
        ("a field after an indented multi-line call",
         '    logger.info(\n        message(count)\n    )\n    return deviceId\n'),
        ("a field after a call opened on its first line", 'logger.info("a" +\n    "b")\nreturn deviceId\n'),
        ("a word holding a field after a lower-case letter",
         'logger.info("v=\\(capacity) \\(microphone) \\(unzipped)")\n'),
        ("an IP address", 'logger.info("v=\\(ipAddress) \\(IPAddress)")\n'),
    )),
    Case("allows a read by text in another file", 'let key = raw["apiKey"]\n', rule=CREDENTIAL, refused=False),
    *(Case(f"refuses {label}", text, rule=INTERPOLATED) for label, text in (
        ("a record built in a helper",
         "static func line(_ c: Customer) -> PayabliLogMessage { \"customer=\\(c.customerId)\" }\n"),
        ("a record held in a typed let", 'let message: PayabliLogMessage = "exp=\\(card.expiryMonth)"\n'),
        ("a field inside a nested call", 'let text = "\\(String(describing: c.customerId))"\n'),
        ("a field after a balanced call", 'let text = "\\(f(a).customerId)"\n'),
        ("a field in a raw string", 'let text = #"v=\\#(email)"#\n'),
        ("a field in any case", 'let text = "\\(CVV)"\n'),
        ("a capitalised field inside a name", 'let text = "\\(billingCity)"\n'),
        ("the bearer ending an interpolation", 'let header = "Bearer \\(token)"\n'),
        ("an allowed name used otherwise", 'let text = "o:\\(orderDescription)"\n'),
        ("a longer name than an allowed one", 'let text = "\\(masksAccountNumberValue)"\n'),
        ("a field in a second interpolation", 'let text = "\\(count) \\(email)"\n'),
        *((f"the field {name}", f'let text = "\\({name})"\n') for name in FIELD_NAMES + WORDS),
        *((f"the probe {probe}", f'let text = "\\({probe})"\n') for probe in PROBES),
        *((f"the spelling {name}", f'let text = "\\({name})"\n') for name in SUFFIXES),
        *((f"the call or name {name}", f'let text = "\\({name})"\n') for name in CALLED),
        *((f"the interpolation {text}", f"let text = {text}\n") for text in SCANNED),
        ("a word ending a longer name", 'let text = "\\(checkNumber)"\n'),
        ("an allowed account name used otherwise", 'let text = "\\(accountType.rawValue.count) \\(accountId!)"\n'),
        ("a check number used otherwise", 'let text = "\\(checkNumber ?? "x")"\n'),
    )),
    *(Case(f"allows {label}", text, rule=INTERPOLATED, refused=False) for label, text in (
        ("a field named in the text after an interpolation", 'let text = "\\(count) emails sent"\n'),
        ("the token provider", 'let text = "\\(tokenProvider) \\(accessTokenProvider)"\n'),
        ("the token provider described", 'let text = "\\(String(describing: tokenProvider))"\n'),
        *((f"the name {name}", f'let text = "\\({name})"\n') for name in INNER),
        ("the bank account's type in its description", 'let text = "type=\\(accountType.rawValue)"\n'),
        ("the account's holder type in the configuration's signature",
         'let text = "achHolderType:\\(accountHolderType?.rawValue ?? "")"\n'),
        ("the account id in the configuration's signature", 'let text = "accountId:\\(accountId ?? "")"\n'),
        ("the check number in the payment details' signature", 'let text = "checkNumber:\\(checkNumber ?? "")"\n'),
        ("an IP address", 'let text = "\\(ipAddress)"\n'),
        ("a word holding a field after a lower-case letter", 'let text = "\\(capacity) \\(microphone)"\n'),
        ("the card number spacing option", 'let text = "spaces:\\(insertsCardNumberSpaces)"\n'),
        ("the account number masking option", 'let text = "masksACH:\\(masksAccountNumber)"\n'),
        ("the routing number checksum option", 'let text = "routingNumber:\\(validatesRoutingNumberChecksum)"\n'),
        ("the expiration separator", 'let text = "separator:\\(expirationSeparator)"\n'),
        ("the formatting's expiration separator",
         'let text = "\\(month)\\(configuration.formatting.expirationSeparator)\\(year)"\n'),
        ("the order text in the configuration's signature",
         'let text = "orderDescription:\\(orderDescription ?? "")"\n'),
    )),
    Case("allows an interpolated field outside Sources", 'let text = "\\(email)"\n', TESTS, False, INTERPOLATED),
]

BARE_NONE = "log_level_bare_none"
CUTOFF = "log_cutoff_outside_logger"
LEVEL_FILE = "Sources/PayabliSDKCore/Logging/LogLevelSetting.swift"
LOGGER = "Sources/PayabliSDKCore/Logging/PayabliLogger.swift"

CASES += [
    Case("refuses a bare .none", "let level: LogLevel? = .none\n", LEVEL_FILE, rule=BARE_NONE),
    Case("refuses a bare .none in a comparison", "let off = level == .none\n", LEVEL_FILE, rule=BARE_NONE),
    Case("refuses a bare .none in a case", "switch level {\ncase .none: break\ndefault: break\n}\n", LEVEL_FILE,
         rule=BARE_NONE),
    Case("refuses a bare .none in the public level file", "let off: LogLevel = .none\n",
         "Sources/PayabliSDKCore/Public/LogLevel.swift", rule=BARE_NONE),
    Case("refuses a bare .none in the Objective-C file", "let off: PayabliLogLevelCode = .none\n",
         "Sources/PayabliSDKCore/Public/PayabliSession+ObjC.swift", rule=BARE_NONE),
    Case("allows LogLevel.none", "let off = LogLevel.none\n", LEVEL_FILE, False, BARE_NONE),
    Case("allows PayabliLogLevelCode.none", "let off = PayabliLogLevelCode.none\n", LEVEL_FILE, False, BARE_NONE),
    Case("allows .none in a comment", "// a bare .none is Optional.none\nlet x = 1\n", LEVEL_FILE, False,
         BARE_NONE),
    Case("allows a longer name than .none", "let mode: Mode = .noneOf\n", LEVEL_FILE, False, BARE_NONE),
    Case("allows .none outside the log-level files", "let x: Int? = .none\n", SOURCE, False, BARE_NONE),
    Case("refuses a bare .none in a log-level test", "let off: LogLevel = .none\n",
         "Tests/PayabliSDKCoreTests/LoggerGateTests.swift", rule=BARE_NONE),
    Case("refuses a bare .none in the sink's tests", "let off: LogLevel = .none\n",
         "Tests/PayabliSDKCoreTests/UnifiedLogSinkLevelTests.swift", rule=BARE_NONE),
    Case("allows .none in another test", "let x: Int? = .none\n", "Tests/PayabliSDKCoreTests/RetryTests.swift", False,
         BARE_NONE),
    Case("refuses a cutoff outside the logger",
         "let logger = PayabliLogger(category: .core, sink: s, cutoff: { .debug })\n", rule=CUTOFF),
    Case("refuses a cutoff with a space before its colon",
         "let logger = PayabliLogger(\n    category: .core,\n    cutoff : f\n)\n",
         "Sources/PayabliSDKCore/Network/Probe.swift", rule=CUTOFF),
    Case("allows a cutoff in the logger", "init(category: Category, cutoff: @escaping () -> LogLevel) {}\n", LOGGER,
         False, CUTOFF),
    Case("allows a cutoff in a comment", "// the cutoff: what is written\nlet x = 1\n", SOURCE, False, CUTOFF),
    Case("allows a cutoff outside Sources", "let l = PayabliLogger(category: .core, sink: s, cutoff: { .debug })\n",
         "Tests/PayabliSDKCoreTests/Probe.swift", False, CUTOFF),
]


def group_at(text: str, start: int) -> str:
    """Return the regex group that opens at `start`, through its matching parenthesis.

    An escaped character and a character class are read as one unit, so a parenthesis in either does not count.

    - Parameter text: the regex.
    - Parameter start: the index of the group's `(`.
    - Returns: the group's text, or an empty string when it never closes.
    """
    depth, index = 0, start
    while index < len(text):
        char = text[index]
        if char == "\\":
            index += 1
        elif char == "[":
            index += 1
            while index < len(text) and text[index] != "]":
                index += 2 if text[index] == "\\" else 1
        elif char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return text[start:index + 1]
        index += 1
    return ""


def names_of(config: str, rule: str) -> str:
    """Return the two name groups a sensitive-field rule's regex lists, each whole: the fields, and the words.

    - Parameter config: the text of .swiftlint.yml.
    - Parameter rule: the rule's name.
    - Returns: both groups, as the regex writes them, or an empty string when the rule lacks either.
    """
    start = config.find(f"\n  {rule}:\n")
    block = config[start:config.find("\n\n", start + 1)] if start != -1 else ""
    fields, words = block.find("(?i:cardholderName"), block.find(f"{WORD_START}(?i:token")
    if -1 in (fields, words):
        return ""
    groups = group_at(block, fields), group_at(block, words + len(WORD_START))
    return " ".join(groups) if all(groups) else ""


# (what it proves, text in the rule, its replacement, and the one rule it is confined to where the text is in two)
MUTATIONS = [
    ("the rule reads Sources/ only",
     "    included: '/Sources/'\n    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink",
     "    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink"),
    ("the sink is the one file excluded", r"excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\.swift$'",
     r"excluded: '/Sources/PayabliSDKCore/Logging/'"),
    ("the sink's exclusion is honoured", r"excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\.swift$'",
     "excluded: '/nowhere/'"),
    ("space is allowed before the colon", r"regex: 'privacy\s*:", "regex: 'privacy:"),
    ("space is allowed after the colon", r"privacy\s*:\s*(/", r"privacy\s*:(/"),
    ("a comment is allowed before the value", r"(/\*[^*]*\*/\s*)?", ""),
    ("space is allowed before .public", r"(OSLogPrivacy)?\s*\.public", r"(OSLogPrivacy)?\.public"),
    ("space is allowed inside a format's braces", r"%\{\s*public\b", r"%\{public\b"),
    ("a format's public specifier may carry more", r"%\{\s*public\b'", r"%\{\s*public\}'"),
    ("the module name is allowed", r"(os\.)?(OSLogPrivacy)?", r"(OSLogPrivacy)?"),
    ("the type name is allowed", r"(os\.)?(OSLogPrivacy)?", r"(os\.)?"),
    ("a longer name is not .public", r"\.public\b|", r"\.public|"),
    ("a format's public specifier is refused", r"|%\{\s*public\b'", "'"),
    ("the vocabulary rule reads Sources/ only",
     "    included: '/Sources/'\n    excluded: '/Sources/(PayabliSDKCore/Logging/PayabliLogMessage",
     "    excluded: '/Sources/(PayabliSDKCore/Logging/PayabliLogMessage"),
    ("PayabliLogMessage.swift is excluded", "(PayabliSDKCore/Logging/PayabliLogMessage|", "("),
    ("PayabliError.swift is excluded", "|PayabliSDKCore/Models/PayabliError|", "|"),
    ("LoggableVocabularies.swift is excluded", "|PayabliSDKTapToPay/LoggableVocabularies)", ")"),
    ("an exclusion starts at Sources/", "excluded: '/Sources/(PayabliSDKCore/Logging/PayabliLogMessage",
     "excluded: '(PayabliSDKCore/Logging/PayabliLogMessage"),
    ("an exclusion names the whole file", r"LoggableVocabularies)\.swift$'", "LoggableVocabularies)'"),
    ("the protocol is refused", "(PayabliLoggable|logDescription|", "(logDescription|"),
    ("logDescription is refused", "|logDescription|", "|"),
    ("an interpolation is refused", "|appendInterpolation)", ")"),
    ("a vocabulary name starts at a word boundary", r"regex: '\b(PayabliLoggable", "regex: '(PayabliLoggable"),
    ("a vocabulary name ends at a word boundary", r"appendInterpolation)\b'", "appendInterpolation)'"),
    ("the literal rule reads the logging folder only", "included: '/Sources/PayabliSDKCore/Logging/'",
     "included: '/Sources/'"),
    ("a String literal initializer is refused",
     r"'\binit\s*\(\s*(?:stringLiteral|unicodeScalarLiteral|extendedGraphemeClusterLiteral)\s+\w+\s*:\s*"
     r"(?:Swift\.)?String\b|", "'"),
    ("each literal initializer is refused", "(?:stringLiteral|unicodeScalarLiteral|extendedGraphemeClusterLiteral)",
     "(?:stringLiteral)"),
    ("the module-qualified String is refused",
     r"extendedGraphemeClusterLiteral)\s+\w+\s*:\s*(?:Swift\.)?String\b",
     r"extendedGraphemeClusterLiteral)\s+\w+\s*:\s*String\b"),
    ("a String appendLiteral is refused", r"|\bappendLiteral\s*\(\s*_\s+\w+\s*:\s*(?:Swift\.)?String\b", ""),
    ("a String literal type is refused",
     r"|\b(?:StringLiteralType|UnicodeScalarLiteralType|ExtendedGraphemeClusterLiteralType)\s*=\s*"
     r"(?:Swift\.)?String\b", ""),
    ("each literal type is refused",
     "(?:StringLiteralType|UnicodeScalarLiteralType|ExtendedGraphemeClusterLiteralType)", "(?:StringLiteralType)"),
    ("a stored String literal is refused", r"|\bliteral\s*:\s*(?:Swift\.)?String\b", ""),
    ("a String initializer is refused", r"|\binit\s*\(\s*_\s+\w+\s*:\s*(?:Swift\.)?String\b'", "'"),
    ("the stored-description rule reads Sources/ only", "    included: '/Sources/'\n" + r"    regex: '\blet\s+`?logDesc",
     r"    regex: '\blet\s+`?logDesc"),
    ("a stored let is refused", r"'\blet\s+`?logDescription\b|", "'"),
    ("a var with a value is refused", r"logDescription`?\s*(?:=|:", r"logDescription`?\s*(?::"),
    ("a typed var with a value is refused", r"(?:=|\n|\{", r"(?:\n|\{"),
    ("a typed var with no value is refused", r"(?:=|\n|\{", r"(?:=|\{"),
    ("the interpolation rule reads Sources/ only",
     "    included: '/Sources/'\n" + r"    regex: 'func\s+`?appendInterp", r"    regex: 'func\s+`?appendInterp"),
    ("Int and Int? are vetted", r"(?:Int\??|Double", "(?:Double"),
    ("Int? is vetted", r"(?:Int\??|", "(?:Int|"),
    ("Double is vetted", "|Double|", "|"),
    ("Decimal is vetted", "|Decimal|", "|"),
    ("Bool is vetted", "|Bool|", "|"),
    ("a loggable is vetted", r"|some\s+PayabliLoggable)|", ")|"),
    ("a list of loggables is vetted", r"|_\s+values\s*:\s*\[\s*some\s+PayabliLoggable\s*\]", ""),
    ("a nested message is vetted", r"|_\s+message\s*:\s*PayabliLogMessage)", ")"),
    ("the payload rule reads Sources/", "    included: '/Sources/'\n" + r"    regex: '\bvar\s+logDescription\s*:\s*String",
     "    included: '/nowhere/'\n" + r"    regex: '\bvar\s+logDescription\s*:\s*String"),
    ("the body runs past a nested brace", r"(?!\n {0,4}\})", r"(?!\})"),
    ("the body ends at its closing brace", r"(?:(?!\n {0,4}\})[\s\S])*?", r"[\s\S]*?"),
    ("case let is refused", r"\bcase\s+(?:(?:let|var)\b|", r"\bcase\s+(?:(?:var)\b|"),
    ("case var is refused", r"(?:(?:let|var)\b|", r"(?:(?:let)\b|"),
    ("a binding inside the case is refused", r"|\.\w+\s*\([^)]*\b(?:let|var)\b)'", r")'"),
    ("a var inside the case is refused", r"[^)]*\b(?:let|var)\b)'", r"[^)]*\b(?:let)\b)'"),
    ("if case is refused", r"\bcase\s+(?:(?:let", r"(?<!if )\bcase\s+(?:(?:let"),
    ("a field matches in any case", "(?i:cardholderName", "(?:cardholderName", SENSITIVE),
    ("a field matches after other letters", "(?=[A-Z]))(?i:cardholderName", r"(?=[A-Z]))\b(?i:cardholderName",
     SENSITIVE),
    ("a field starts a word or a capitalised part", r"(?:(?:(?<![A-Za-z])|(?=[A-Z]))(?i:", r"(?:(?i:", SENSITIVE),
    ("a capitalised part of a name is read", r"(?:(?<![A-Za-z])|(?=[A-Z]))", r"(?:(?<![A-Za-z]))", SENSITIVE),
    ("an IP address is not an address", r"(?<!\bip)address", "address", SENSITIVE),
    ("a field matches before other letters", "|shippingState)|", r"|shippingState)\b|", SENSITIVE),
    ("the span stops at the call's end", r"|(?:(?!\)\s*\n)[\s\S]){0,160}?)", r"|[\s\S]{0,160}?)"),
    ("the span stops only at a parenthesis ending a line", r"(?!\)\s*\n)", r"(?!\))"),
    ("a wrapped call is read to its closing line", r"(?:(?!\n\1\))[\s\S]){0,400}?", r"[\s\S]{0,400}?"),
    ("a wrapped call crosses a line ending in a parenthesis", r"(?!\n\1\))", r"(?!\)\s*\n)"),
    ("a wrapped call ends at its own indentation", r"(?!\n\1\))", r"(?!\n[ \t]*\))"),
    ("the call's indentation is read whole", r"^([ \t]*+)", r"^([ \t]*)"),
    ("a wrapped call is read past its first line", r"\((?:[ \t]*\n(?:", r"\((?:[ \t]*\n\n(?:"),
    *((f"{name} is a field", r"|(?<!\bip)address" if name == "address" else f"|{name}", "", SENSITIVE)
      for name in NEW_NAMES),
    ("the interpolation rule reads Sources/ only", "    included: '/Sources/'\n    regex: '\\\\#*",
     "    regex: '\\\\#*", INTERPOLATED),
    ("a raw string's interpolation is read", r"'\\#*\(", r"'\\\(", INTERPOLATED),
    ("an interpolation is read into a nested call", r"|\([^()\n]*\)|\()*?", r"|\([^()\n]*\))*?", INTERPOLATED),
    ("an interpolation is read past a balanced call", r"|\([^()\n]*\)|\()*?", r"|\()*?", INTERPOLATED),
    ("an interpolation ends at its closing parenthesis", r"(?:[^()\n]|", r"(?:[^\n]|", INTERPOLATED),
    ("the card number spacing option is allowed", "insertsCardNumberSpaces|", "", INTERPOLATED),
    ("the account number masking option is allowed", "|masksAccountNumber|", "|", INTERPOLATED),
    ("the routing number checksum option is allowed", "|validatesRoutingNumberChecksum|", "|", INTERPOLATED),
    ("the expiration separator is allowed", r"|(?:configuration\.formatting\.)?expirationSeparator|", "|",
     INTERPOLATED),
    ("the formatting's expiration separator is allowed", r"(?:configuration\.formatting\.)?", "", INTERPOLATED),
    ("the order text in the signature is allowed", r'|orderDescription \?\? ""|', "|", INTERPOLATED),
    ("an allowed interpolation is written whole", r'accountType\.rawValue)\))', r'accountType\.rawValue))',
     INTERPOLATED),
    ("the account id in the signature is allowed", r'|accountId \?\? ""', "", INTERPOLATED),
    ("the holder type in the signature is allowed", r'|accountHolderType\?\.rawValue \?\? ""', "", INTERPOLATED),
    ("the bank account's type is allowed", r'|accountType\.rawValue', "", INTERPOLATED),
    ("a field starts a word or a capitalised part of an interpolation", r"(?:(?<![A-Za-z])|(?=[A-Z]))(?i:",
     "(?i:", INTERPOLATED),
    ("an interpolated field matches in any case", "(?i:cardholderName", "(?:cardholderName", INTERPOLATED),
    *((f"{name} is a field", f"|{name}|", "|", rule) for name in FIELD_NAMES for rule in (SENSITIVE, INTERPOLATED)),
    *((f"{word} is a word", f"|{word}|", "|", rule) for word in WORDS[1:-1] for rule in (SENSITIVE, INTERPOLATED)),
    *((f"{WORDS[0]} is a word", f"(?i:{WORDS[0]}{PROVIDER}|", "(?i:", rule) for rule in (SENSITIVE, INTERPOLATED)),
    *((f"{WORDS[-1]} is a word", f"|{WORDS[-1]})", ")", rule) for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a token provider is not a token ({rule})", f"token{PROVIDER}|", "token|", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a called token provider is a token ({rule})", f"token{PROVIDER}|", "token(?!Provider)|", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a token provider called through an optional is a token ({rule})", f"token{PROVIDER}|",
       f"token{PROVIDER.replace('(?!]', '(!]')}|", rule) for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a token provider force-called is a token ({rule})", f"token{PROVIDER}|",
       f"token{PROVIDER.replace('(?!]', '(?]')}|", rule) for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a token provider called after a space is a token ({rule})", f"token{PROVIDER}|",
       f"token{PROVIDER.replace('|[' + chr(92) + 's)]*' + chr(92) + '(', '')}|", rule) for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a parenthesized token provider called is a token ({rule})", f"token{PROVIDER}|",
       f"token{PROVIDER.replace('[' + chr(92) + 's)]*', chr(92) + 's*')}|", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a token provider called as a function is a token ({rule})", f"token{PROVIDER}|",
       f"token{PROVIDER.replace('|' + chr(92) + 's*' + chr(92) + '.' + chr(92) + 's*callAsFunction', '')}|", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    ("an access token provider called is a token", f"accessToken{PROVIDER}|", "accessToken(?!Provider)|", SENSITIVE),
    ("an access token provider is not an access token", f"accessToken{PROVIDER}|", "accessToken|", SENSITIVE),
    *((f"a word starts a word or a capitalised part ({rule})", f"{WORD_START}(?i:token", "(?i:token", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word starts after a lower-case letter or as an acronym ends only ({rule})",
       "|(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]))(?i:token", "|(?=[A-Z]))(?i:token", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word starts where an acronym ends ({rule})", "|(?<=[A-Z])(?=[A-Z][a-z]))(?i:token", ")(?i:token", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word's plural is read ({rule})", "|cvc)s?(?![a-z]))'", "|cvc)(?![a-z]))'", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word before a capitalised part is read ({rule})", "|cvc)s?(?![a-z]))'", "|cvc)s?(?![A-Za-z]))'", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word ends before a lower-case letter ({rule})", "|cvc)s?(?![a-z]))'", "|cvc)s?)'", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    ("a word is read in an interpolation only",
     r"|\\#*\((?:[^()\n]|\([^()\n]*\)|\()*?(?:(?<![A-Za-z])|(?<=[a-z])", r"|(?:(?<![A-Za-z])|(?<=[a-z])", SENSITIVE),
    ("a word is read in a raw string's interpolation", r"|\\#*\((?:", r"|\\\((?:", SENSITIVE),
    ("a word is read into a nested call", r"|\([^()\n]*\)|\()*?", r"|\([^()\n]*\))*?", SENSITIVE),
    ("a word is read past a balanced call", r"|\([^()\n]*\)|\()*?", r"|\()*?", SENSITIVE),
    ("a word is read past a string key", r"|\\#*\((?:[^()\n]|", r'|\\#*\((?:[^()\n"]|', SENSITIVE),
    ("a word is read to its interpolation's end only", r"|\\#*\((?:[^()\n]|", r"|\\#*\((?:[^\n]|", SENSITIVE),
    ("the check number in the signature is allowed", r'|checkNumber \?\? ""|', "|", INTERPOLATED),
    ("an interpolated field names a field the log rule names", "|city|", "|", INTERPOLATED),
    *((f"a field appended to {rule} alone is in both rules", "|shippingState)", "|shippingState|ssn)", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    *((f"a word appended to {rule} alone is in both rules", "|cvc)", "|cvc|ssn)", rule)
      for rule in (SENSITIVE, INTERPOLATED)),
    ("the credential rule reads the reader's file only",
     r"included: '/Sources/PayabliSDKTapToPay/Adapters/FiservCardReader\.swift$'", "included: '/Sources/'"),
    ("a credential read starts at a word boundary", r"regex: '\braw\s*\[", r"regex: 'raw\s*\["),
    ("a key read is allowed", r"(?!\.\w+\s*\]|", r"(?!"),
    ("space before a key does not give a match back", r"\[\s*+(?!", r"\[\s*(?!"),
    ("a key read ends at its bracket", r"\.\w+\s*\]|", r"\.\w+|"),
    ("a key from a list is allowed", r"|\$0\s*\])'", r")'"),
    ("a key from a list ends at its bracket", r"|\$0\s*\])'", r"|\$0)'"),
    ("a backticked interpolation is read", r"func\s+`?appendInterpolation`?(?![\w`])", r"func\s+appendInterpolation\b"),
    ("a longer name is not an interpolation", r"appendInterpolation`?(?![\w`])", r"appendInterpolation`?"),
    ("an observed logDescription is refused", r"|\{\s*(?:didSet|willSet)\b))'", r"))'"),
    ("a backticked logDescription is refused", r"\bvar\s+`?logDescription`?", r"\bvar\s+logDescription"),
    ("a backticked let is refused", r"\blet\s+`?logDescription", r"\blet\s+logDescription"),
    ("a vetted signature ends at its body", r"PayabliLogMessage)\s*\)\s*\{)'", r"PayabliLogMessage)\s*\))'"),
    ("a bare .none is refused after a word", r"(?<![\w)\]>?!])\.none\b", r"(?<![)\]>?!])\.none\b"),
    ("a bare .none is a whole name", r"(?<![\w)\]>?!])\.none\b", r"(?<![\w)\]>?!])\.none"),
    ("the public level file is read", r"|Public/LogLevel\.swift$", r""),
    ("the Objective-C file is read", r"|Public/PayabliSession\+ObjC\.swift$", r""),
    ("the log-level tests are read", r"|Tests/PayabliSDKCoreTests/(LogLevel|LoggerGate|SessionLogLevel|UnifiedLogSink)\w*\.swift$",
     r""),
    ("the sink's tests are read", r"|SessionLogLevel|UnifiedLogSink)", r"|SessionLogLevel)"),
    ("a comment may hold a bare .none", "    excluded_match_kinds: [comment, doccomment, string]\n", "", BARE_NONE),
    ("the cutoff rule reads Sources/ only", "included: '/Sources/'", "included: '/'", CUTOFF),
    ("the logger may pass a cutoff", r"excluded: '/Sources/PayabliSDKCore/Logging/PayabliLogger\.swift$'",
     r"excluded: '/Nothing/'"),
    ("a cutoff may have a space before its colon", r"'\bcutoff\s*:'", r"'\bcutoff:'"),
    ("a comment may name the cutoff",
     "regex: '\\bcutoff\\s*:'\n    excluded_match_kinds: [comment, doccomment, string]", "regex: '\\bcutoff\\s*:'"),
]


class LintRunError(Exception):
    """SwiftLint did not answer: it exited with an error status, printed no JSON list, or dropped a rule it could not
    read, so no rule's answer is known."""


def lint(config: str, cases: list[Case]) -> list[tuple[bool, str]]:
    """Lint every case's file with `config` in one SwiftLint run of the cases' rules, each file under its own folder at
    the case's path, and read each case's answer from its own rule's violations in its own file.

    - Parameter config: the text of .swiftlint.yml.
    - Parameter cases: the files, their paths and the expected answers.
    - Returns: per case, whether its rule answered as the case expects, and what SwiftLint said of its file.
    - Throws: `LintRunError` when SwiftLint gave no answer to read.
    """
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        (root / ".swiftlint.yml").write_text(config, encoding="utf-8")
        paths = [f"case{index:04}/{case.path}" for index, case in enumerate(cases)]
        for case, path in zip(cases, paths):
            (root / path).parent.mkdir(parents=True)
            (root / path).write_text(case.text, encoding="utf-8")
        rules = [argument for rule in sorted({case.rule for case in cases}) for argument in ("--only-rule", rule)]
        run = subprocess.run(["swiftlint", "lint", "--quiet", "--no-cache", "--reporter", "json", *rules, *paths],
                             cwd=root, capture_output=True, text=True, check=False, timeout=300)
    try:
        violations = json.loads(run.stdout) if run.returncode in (0, 2) else None
    except json.JSONDecodeError:
        violations = None
    if not isinstance(violations, list):
        raise LintRunError(f"swiftlint exited {run.returncode}\n{run.stdout}{run.stderr}")
    # SwiftLint drops a rule whose configuration it cannot read, warns, and still exits 0 with that rule silent.
    if any(warning in run.stderr for warning in ("Invalid configuration for", "is not a valid rule identifier")):
        raise LintRunError(f"swiftlint dropped a rule\n{run.stderr}")
    found: dict[tuple[str, str], list[str]] = {}
    for violation in violations:
        path = Path(violation["file"]).resolve().relative_to(root).as_posix()
        found.setdefault((path, violation["rule_id"]), []).append(f"{violation['line']}: {violation['reason']}")
    results = []
    for case, path in zip(cases, paths):
        reasons = found.get((path, case.rule), [])
        results.append((bool(reasons) == case.refused, "\n".join(reasons) or "no violation"))
    return results


def run_cases(config: str) -> list[tuple[Case, bool, str]]:
    results = [(case, *answer) for case, answer in zip(CASES, lint(config, CASES))]
    logged, interpolated = names_of(config, SENSITIVE), names_of(config, INTERPOLATED)
    same = Case("the interpolation rule names the log rule's fields", "", rule=INTERPOLATED)
    return results + [(same, bool(logged) and logged == interpolated, f"{SENSITIVE}: {logged}\n{INTERPOLATED}: "
                                                                        f"{interpolated}")]


def mutated(config: str, old: str, new: str, rule: str | None) -> str | None:
    """Apply one mutation, within one rule when it names one.

    - Parameter config: the text of .swiftlint.yml.
    - Parameter old: the text the mutation replaces, which must occur once where it applies.
    - Parameter new: its replacement.
    - Parameter rule: the rule the mutation is confined to, or nil for the whole file.
    - Returns: the mutated text, or nil when `old` does not occur exactly once.
    """
    start = config.find(f"\n  {rule}:\n") if rule else 0
    end = config.find("\n\n", start + 1) if rule else len(config)
    if end == -1:
        end = len(config)
    if start == -1 or config[start:end].count(old) != 1:
        return None
    return config[:start] + config[start:end].replace(old, new) + config[end:]


def answered(config: str | None) -> list[tuple[Case, bool, str]] | LintRunError | None:
    """Run every case against a mutated config.

    - Parameter config: the mutated text, or nil when the mutation did not apply.
    - Returns: the cases' results, the error when SwiftLint gave no answer, or nil when there was no config.
    """
    if config is None:
        return None
    try:
        return run_cases(config)
    except LintRunError as error:
        return error


def main() -> int:
    config = CONFIG.read_text(encoding="utf-8")
    try:
        results = run_cases(config)
    except LintRunError as error:
        print(f"FAIL the unmutated rules: {error}")
        return 1
    failed = [(case, output) for case, ok, output in results if not ok]
    for case, output in failed:
        print(f"FAIL {case.label}\n{output}")
    if failed:
        return 1
    print(f"{len(results)} cases passed")
    if "--mutate" not in sys.argv[1:]:
        return 0
    # A config SwiftLint cannot parse, or one rule it cannot read, must read as no answer, so a mutation that only
    # breaks the run is not caught.
    unread = mutated(config, "|cvc)", "|cvc)(", SENSITIVE)
    for broken in (config + "\n  unclosed: [\n", unread):
        if broken is None or not isinstance(answered(broken), LintRunError):
            print("FAIL a run SwiftLint could not answer was read as the rules' answers")
            return 1
    survived = 0
    changes = [mutated(config, old, new, rule[0] if rule else None) for _, old, new, *rule in MUTATIONS]
    with ThreadPoolExecutor(max_workers=6) as pool:
        answers = pool.map(answered, changes)
        for (proof, old, *_), results in zip(MUTATIONS, answers):
            if results is None:
                print(f"MUTATION NOT APPLIED {proof}: the rule no longer contains {old!r} once")
                survived += 1
            elif isinstance(results, LintRunError):
                print(f"SURVIVED {proof}: SwiftLint gave no answer, so no rule was read\n{results}")
                survived += 1
            elif all(ok for _, ok, _ in results):
                print(f"SURVIVED {proof}: no case noticed")
                survived += 1
    print(f"{len(MUTATIONS) - survived} of {len(MUTATIONS)} mutations caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())

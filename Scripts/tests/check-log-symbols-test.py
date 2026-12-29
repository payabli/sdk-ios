#!/usr/bin/env python3
"""Test Scripts/check-log-symbols.py against object files compiled from fixture sources.

A small stand-in for each shipped target is compiled once, against the iOS simulator SDK and with the coverage
instrumentation CI builds with, into the folders a Debug build leaves. Each case compiles one more file into that
tree: a refused case must be refused with its reason, and an allowed case must draw no refusal at all. Beside the
cases written out, one case per name the check refuses calls that name: a C name bound with `@_silgen_name`, and a Swift
one through C naming a symbol the iOS SDK exports for it, which is checked to demangle to that name. A few cases
need a tree of their own, such as one with no sink, and run separately. `--mutate` then breaks each guarantee
listed in MUTATIONS, one at a time and in a copy of the check, and fails unless some case changes its verdict.
`--mutate INDEX/TOTAL` breaks one part of them, counting from 0, so that several jobs can share the list.

    python3 Scripts/tests/check-log-symbols-test.py [--mutate [INDEX/TOTAL]]
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

CHECK = Path(__file__).resolve().parents[1] / "check-log-symbols.py"
REPO = CHECK.parents[1]
SINK_SOURCE = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
MESSAGE_SOURCE = "Sources/PayabliSDKCore/Logging/PayabliLogMessage.swift"
ALLOWED_FILE = "Scripts/log-symbols-allowed.txt"
INTERMEDIATES = "Build/Intermediates.noindex/PayabliSDK.build"
CONFIGURATIONS = ("Debug-iphonesimulator", "Release-iphoneos", "Release-iphonesimulator")
SWIFTC = ["xcrun", "--sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios18.0-simulator",
          "-parse-as-library", "-profile-generate", "-profile-coverage-mapping", "-package-name", "PayabliSDK"]
WRITES = "which writes to the log or the console"
MANIFEST_HEAD = "// swift-tools-version: 5.9\nimport PackageDescription\n"
DEPENDS = "depends on another package"
PLUGIN_USE = "uses a build plugin"
OTHER_TARGET = "declares the binary target B"
UNSAFE = "passes unsafe compiler flags"
UNREADABLE = "SwiftPM could not read it"
ELSEWHERE = "is compiled from Other, outside"
CLIMBS = "is compiled from Sources/../Unscanned, outside"
SHIPPED_IN_TESTS = "is compiled from Tests/Production, outside"
NO_PATH = "P names no path"
TEST_NAMED = "PayabliSDKNewTests is named like a test bundle"
MESSAGE_OBJECT = "PayabliSDKCore/PayabliLogMessage.o"
SINK_OBJECT = "PayabliSDKCore/UnifiedLogSink.o"
NOT_READ = "which is not a Swift file under Sources, ThirdParty that the source rules read"
NOT_PINNED = "not from this file, which this check pins"
BRANCHED = "so it can build something else"
# How Xcode 26 compiles a message send: through objc_msgSend, with no stub per selector. Its compiler has no flag
# for it and sends that way already, so the flag goes only to a compiler that lists it.
NO_STUBS = (("-Xfrontend", "-disable-objc-msgsend-selector-stubs")
            if "-disable-objc-msgsend-selector-stubs" in subprocess.run(
                ["xcrun", "swift-frontend", "-help-hidden"], capture_output=True, text=True, check=False,
                timeout=60).stdout else ())
UNIFIED = f"Only {SINK_SOURCE} uses it"
UNLISTED = f"which {ALLOWED_FILE} does not list"
MODULE = "Add a module to MODULES"
BOUND = "which binds a symbol by name"
BUILT = "which makes a literal-only type"
FLAGGED = "which passes the compiler a flag"
BORROWED = "Write what a log record holds in the vocabulary files"
UNREAD_TREE = "has a line this check cannot read"
OTHER_SOURCE = "which compiles source these checks do not read"
INLINED = "which copies a function's body into another file's object"
SHIMMED = "a runtime shims module"
RUNTIME_FOUND = "which finds a type by its mangled name through a runtime function"
FOUND_BY_NAME = "which finds a method or a type by its name"
# Symbols the fixtures emit and the SDK build does not: the fixtures target iOS 18 and subclass UIView.
FIXTURE_ALLOWED = ["_OBJC_CLASS_$_UIView", "_OBJC_METACLASS_$_UIView", "_objc_msgSend$initWithCoder:",
                   "_swift_deallocPartialClassInstance", "_swift_getTypeByMangledNameInContext2",
                   "_swift_getTypeByMangledNameInContextInMetadataState2"]
VOCABULARY = "What a log record may hold is declared"
MEMBER = "Build a PayabliLogMessage from a literal"
LOOKS_UP = "which finds a function or a class by its name"
ONLY = "may call"
UNLISTED_MEMBER = "that TYPE_RULES in this check does not list"
OWN_MIRROR = "A loggable type keeps the mirror Swift gives it"
DECODED = "decode it, from the service's answer"
UNPINNED = "Add the type to LOGGABLE_TYPES"
ROUTE_MADE = "A route is made only by its literal initializer"
CODE_MADE = "A response code is made only by decoding the service's answer"
ID_MADE = "A transaction id is made only by decoding the service's answer"
RECORD_MADE = "A log record is made only by its literal and the interpolations INTERPOLATIONS lists"
HIDDEN = "An existential, opaque or generic type hides the type of a value it takes or returns"
SHARED = "A static or global variable can hold text another file stored in it"
AROUND_RECORD = "which a vocabulary file defines around a log record"
CLOSURE_RECORD = "A closure's own type names a log record"
CLOSURE_HIDDEN = "A closure's own existential, opaque or generic type hides"
CARRYING = ("extension PayabliDeclineError {\n"
            "    public func carrying(httpStatus: Int?, rawCode: String?, loggedCode: ResponseCode?)\n"
            "        -> PayabliDeclineError {\n        let made = {CLOSURE}\n        _ = made\n        return self\n"
            "    }\n}\n")
# Code over the decline's stored code inside declarations that do not name it: closures, a local function, a list, a
# forwarder, and a default argument of a listed function.
OVER_HELD_CODE = ("private struct Pair {\n    let count: Int\n}\n\n"
                  "extension PayabliDeclineError {\n"
                  "    public var codeCount: Int {\n        let codes = [loggedCode]\n"
                  "        let readers: [() -> ResponseCode?] = [{ self.loggedCode }]\n"
                  "        let paired = { (pair: Pair, code: ResponseCode?) in pair.count + (code == nil ? 0 : 1) }\n"
                  "        func one(_ code: ResponseCode?) -> Int { code == nil ? 0 : 1 }\n"
                  "        return codes.count + (loggedCode.map { _ in 1 } ?? 0) + one(readers[0]())\n"
                  "            + paired(Pair(count: 1), loggedCode)\n    }\n"
                  "    public func later() -> () -> Int { { self.loggedCode == nil ? 0 : 1 } }\n"
                  "    public func carrying(httpStatus: Int?, rawCode: String? = \"x\", loggedCode: ResponseCode?)\n"
                  "        -> PayabliDeclineError { self }\n}\n")
GENERIC_HAND = ("public func hand<T>(_ text: String, to sink: (T) -> Void) {\n"
                "    sink(PayabliLogMessage(unchecked: text) as! T)\n}\n")
ANY_HAND = ("public func hand(_ text: String, to sink: (Any) -> Void) {\n"
            "    sink(PayabliLogMessage(unchecked: text))\n}\n")
LOGGED_TEXT = "extension String {\n    public var logged: PayabliLogMessage { PayabliLogMessage(unchecked: self) }\n}\n"
VERBATIM = "public func verbatim(_ text: String) -> PayabliLogMessage { PayabliLogMessage(unchecked: text) }\n"
TRANSACTION_ID = ("public struct TransactionId: Decodable, PayabliLoggable {\n    private let paypoint: Int\n"
                  "    public init(from decoder: any Decoder) throws {\n"
                  "        paypoint = try decoder.singleValueContainer().decode(Int.self)\n    }\n"
                  '    public var logDescription: String { "x" }\n}\n')
STRING_INTERPOLATION = ("extension PayabliLogMessage.StringInterpolation {\n"
                        "    public mutating func appendInterpolation(_ value: String) { unchecked += value }\n}\n")
STRING_SIGNATURE = "PayabliSDKCore.PayabliLogMessage.StringInterpolation.appendInterpolation(Swift.String) -> ()"
MESSAGE_INTERPOLATION = "PayabliSDKCore.PayabliLogMessage.StringInterpolation.appendInterpolation"


def text_interpolation(spelling: str) -> str:
    return f"extension PayabliLogMessage.StringInterpolation {{\n    {spelling}\n}}\n"


THROWING = text_interpolation("public mutating func appendInterpolation(_ value: String) throws { unchecked += value }")
WAITING = text_interpolation("public mutating func appendInterpolation(_ value: String) async { unchecked += value }")
RETURNING = text_interpolation(
    "@discardableResult public mutating func appendInterpolation(_ value: String) -> Bool {\n"
    "        unchecked += value\n        return true\n    }")
FLAG_RETURNING = text_interpolation(
    "@discardableResult public mutating func appendInterpolation(_ value: Bool) -> Bool {\n"
    "        unchecked += \"b\"\n        return value\n    }")
CONSTRAINED = ("extension StringInterpolationProtocol where Self == PayabliLogMessage.StringInterpolation {\n"
               "    public mutating func appendInterpolation(_ value: String) { self.unchecked += value }\n}\n")
UNCONSTRAINED = ("extension StringInterpolationProtocol {\n"
                 "    public mutating func appendInterpolation(_ value: String) {}\n}\n")
TEXT_CALLER = 'import PayabliSDKCore\n\npublic func f(_ s: String) -> PayabliLogMessage {\n    "v=\\(s)"\n}\n'
CONSTRAINED_SIGNATURE = ("(extension in PayabliSDKCore):Swift.StringInterpolationProtocol< where A == "
                         "PayabliSDKCore.PayabliLogMessage.StringInterpolation>.appendInterpolation(Swift.String) "
                         "-> ()")
TAP_IMPORT = "import Foundation\nimport PayabliSDKCore\nimport PayabliSDKTapToPay\n\n"
TAP_FOLDER = "PayabliSDKTapToPay-t.build"


def decoding(type_name: str) -> str:
    return TAP_IMPORT + ("public func f(_ d: Data) -> Bool {\n"
                         f"    (try? JSONDecoder().decode({type_name}.self, from: d)) != nil\n}}\n")

CORE = {
    "PayabliLogMessage.swift": '''
package protocol PayabliLoggable {
    var logDescription: String { get }
}

public struct PayabliLogMessage: ExpressibleByStringInterpolation {
    public typealias StringLiteralType = StaticString
    public let rendered: String

    public init(stringLiteral value: StaticString) { rendered = value.description }
    public init(stringInterpolation: StringInterpolation) {
        rendered = longestDigitRun(stringInterpolation.unchecked) > 11 ? "[REDACTED]" : stringInterpolation.unchecked
    }
    public init(unchecked text: String) { rendered = text }

    public static func + (lhs: PayabliLogMessage, rhs: PayabliLogMessage) -> PayabliLogMessage {
        PayabliLogMessage(unchecked: lhs.rendered + rhs.rendered)
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var unchecked = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: StaticString) { unchecked += literal.description }
        public mutating func appendInterpolation(_ value: Int) { unchecked += String(value) }
        package mutating func appendInterpolation(_ value: some PayabliLoggable) { unchecked += value.logDescription }
    }
}

public struct RouteTemplate: PayabliLoggable, ExpressibleByStringLiteral {
    private let literal: StaticString
    public init(stringLiteral value: StaticString) { literal = value }
    public var path: String { literal.description }
    public var logDescription: String { path }
}

public enum ErrorDomain: PayabliLoggable {
    case cancelled, other
    public init(of error: any Error) { self = error is CancellationError ? .cancelled : .other }
    public var logDescription: String { self == .cancelled ? "cancelled" : "other" }
}

public struct ResponseCode: Decodable, PayabliLoggable {
    private let digits: Int
    public init(from decoder: any Decoder) throws { digits = try decoder.singleValueContainer().decode(Int.self) }
    public var logDescription: String { String(digits) }
}

public struct Amount {
    public init() {}
    public var logDescription: String { "1" }
}

public func printReceipt() {}

private func longestDigitRun(_ text: String) -> Int {
    var longest = 0, run = 0
    for scalar in text.unicodeScalars {
        let numericType = scalar.properties.numericType
        run = numericType == .decimal || numericType == .digit ? run + 1 : 0
        longest = max(longest, run)
    }
    return longest
}
''',
    "PayabliErrorTypeCode.swift": '''
public enum PayabliErrorTypeCode: Int {
    case failed = 1001
}
''',
    "PayabliError.swift": '''
public enum PayabliErrorType: Sendable, PayabliLoggable {
    case failed
    public var logDescription: String { "failed" }
}

public struct PayabliDeclineError: Decodable {
    public let reason: String?
    public let loggedCode: ResponseCode?
    public init(from decoder: any Decoder) throws {
        reason = try decoder.singleValueContainer().decode(String.self)
        loggedCode = [1].map { $0 + 1 }.isEmpty ? nil : nil
    }
}

public extension PayabliErrorType {
    var number: Int { PayabliErrorTypeCode.failed.rawValue }
}
''',
    "ResponseEnvelope.swift": '''
public struct PayabliV2Envelope<T: Decodable>: Decodable {
    public let code: ResponseCode
    public let data: T?
}
''',
    "PayabliResponse.swift": '''
import Foundation

public struct PayabliResponse {
    public let statusCode: Int
    public init(statusCode: Int, headers: [String: String], body: Data) { self.statusCode = statusCode }
    public static func withoutBody(statusCode: Int) -> PayabliResponse {
        PayabliResponse(statusCode: statusCode, headers: [:], body: Data())
    }
}
''',
    "RouteSize.swift": '''
public extension RouteTemplate {
    var count: Int { 1 }
    static var depth: Int { 2 }
}
''',
    "PayabliService.swift": '''
import Foundation

struct ErrorCodeBody: Decodable {
    let code: ResponseCode?
}

public func readCode(_ body: Data) -> Bool { (try? JSONDecoder().decode(ErrorCodeBody.self, from: body)) != nil }
public func answer() -> PayabliResponse { PayabliResponse(statusCode: 402, headers: [:], body: Data()) }
public func domain(of error: any Error) -> ErrorDomain { ErrorDomain(of: error) }
''',
    "UnifiedLogSink.swift": '''
import os

public struct UnifiedLogSink {
    public init() {}
    public func write(_ message: PayabliLogMessage, category: PayabliLogger.Category = .core) {
        let logger = Logger(subsystem: "sdk", category: category.rawValue)
        #if DEBUG
        logger.info("\\(message.rendered, privacy: .public)")
        #else
        logger.info("\\(message.rendered, privacy: .private)")
        #endif
    }
}
''',
    "PayabliLogger.swift": '''
public struct PayabliLogger {
    public enum Category: String {
        case core
    }
}

public func logCount(_ count: Int) {
    UnifiedLogSink().write("count \\(count) \\(PayabliErrorType.failed)")
}
''',
}
BASE = {
    "PayabliSDKTapToPay": {
        "LoggableVocabularies.swift": '''
import PayabliSDKCore

public struct TransactionId: Decodable, PayabliLoggable {
    private let paypoint: Int
    public init(from decoder: any Decoder) throws { paypoint = try decoder.singleValueContainer().decode(Int.self) }
    public var logDescription: String { String(paypoint) }
}

public enum CardNetwork: PayabliLoggable {
    case visa, other
    public init(parsing text: String?) { self = text == "VISA" ? .visa : .other }
    public var logDescription: String { self == .visa ? "visa" : "other" }
}

public enum ReaderTransactionState: PayabliLoggable {
    case captured, other
    public init(parsing text: String?) { self = text == "CAPTURED" ? .captured : .other }
    public var logDescription: String { self == .captured ? "CAPTURED" : "other" }
}

public enum LoggedCustomerField: PayabliLoggable {
    case email
    public var logDescription: String { "email" }
}

public struct CustomerFieldPresence: PayabliLoggable {
    let isSet: Bool
    public init(field: LoggedCustomerField, isSet: Bool) { self.isSet = isSet }
    public init(field: LoggedCustomerField, isSet: Bool, text: String?) { self.isSet = isSet }
    public var logDescription: String { isSet ? "[REDACTED]" : "[nil]" }
}
''',
        "TTPTransactionWireFormat.swift": '''
import PayabliSDKCore

public struct InitiateData: Decodable {
    public let id: TransactionId
}
''',
        "TTPTransactionClient.swift": '''
import Foundation
import PayabliSDKCore

public func opened(_ body: Data) -> Bool {
    (try? JSONDecoder().decode(PayabliV2Envelope<InitiateData>.self, from: body)) != nil
}
''',
        "Charge.swift": '''
import PayabliSDKCore

public func charged(_ count: Int) {
    UnifiedLogSink().write("charged \\(count)")
}
''',
    },
    "PayabliSDKPayIn": {
        "Form.swift": '''
import Foundation
import PayabliSDKCore

public func submitted(_ count: Int) {
    let message: PayabliLogMessage = "form \\(count)"
    UnifiedLogSink().write(message + "sent")
}
''',
    },
    "PayabliSDKTelemetry": {"Version.swift": "public let version = 1\n"},
    "PayabliCardReaderCore": {"Reader.swift": "import Foundation\n\npublic func read() -> Int { 1 }\n"},
}
# Another Tap to Pay file whose declarations a vocabulary file may reach.
NAMES = '''
public protocol Marked {}

public enum DeviceRoute: String, CaseIterable {
    case idle, waiting

    public var name: String {
        switch self {
        case .idle: "idle"
        case .waiting: "waiting"
        }
    }
}

public enum Namer {
    public static func name(of phase: DeviceRoute) -> String { phase.name }
}
'''
# Stand-ins for the sink, each in a tree of its own.
QUIET_SINK = "public struct UnifiedLogSink { public init() {} }\n"
CLEAR_SINK = ('import os\n\npublic func write(_ text: String) {\n'
              '    Logger().info("\\(text, privacy: .private) then \\(text, privacy: .public)")\n}\n')
FORMATLESS_SINK = "import os\n\npublic func enabled() -> Bool {\n    OSLog.default.isEnabled(type: .info)\n}\n"
NSLOG_SINK = 'import Foundation\nimport os\n\npublic func write() {\n    Logger().info("x")\n    NSLog("x")\n}\n'


@dataclass
class Case:
    label: str
    source: str
    refused: str | None
    target: str = "PayabliSDKPayIn"
    folder: str | None = None
    file: str | None = None
    arch: str = "arm64"
    language: str = "swift"
    configurations: tuple[str, ...] = CONFIGURATIONS


def refused(label: str, source: str, reason: str = WRITES, **where: str) -> Case:
    return Case(label, source, reason, **where)


def allowed(label: str, source: str, **where: str) -> Case:
    return Case(label, source, None, **where)


CORE_IMPORT = "import PayabliSDKCore\n\n"
SUBSTRING_CONFORMANCE = (CORE_IMPORT + "extension Substring: PayabliLoggable {\n"
                         "    public var logDescription: String { String(self) }\n}\n")
CASES = [
    refused("refuses print", 'public func f() { print("x") }\n'),
    refused("refuses debugPrint", 'public func f() { debugPrint("x") }\n'),
    refused("refuses dump", "public func f() { dump(1) }\n"),
    refused("refuses print into a stream", 'public func f() { var text = ""; print("x", to: &text) }\n'),
    refused("refuses print taken as a value", "public func f() { let write = print; _ = write }\n"),
    refused("refuses NSLog", 'import Foundation\n\npublic func f() { NSLog("x") }\n'),
    refused("refuses NSLogv", 'import Foundation\n\npublic func f() { NSLogv("x", getVaList([])) }\n'),
    refused("refuses NSLogv bound by its symbol name",
            '@_silgen_name("NSLogv") func rawLog(_ format: UnsafeRawPointer?, _ arguments: CVaListPointer)\n'
            "public func f() { rawLog(nil, getVaList([])) }\n"),
    refused("refuses an asl function bound by its symbol name",
            '@_silgen_name("asl_log") func rawASL(_ client: OpaquePointer?)\npublic func f() { rawASL(nil) }\n'),
    refused("refuses syscall bound by its symbol name",
            '@_silgen_name("syscall") func rawSyscall(_ number: Int32) -> Int32\n'
            "public func f() { _ = rawSyscall(4) }\n"),
    refused("refuses a Swift runtime report bound by its symbol name",
            '@_silgen_name("swift_reportError") func rawReport(_ flags: UInt32, _ text: UnsafePointer<CChar>)\n'
            'public func f() { rawReport(0, "x") }\n'),
    refused("refuses the unified log bound by its symbol name",
            '@_silgen_name("_os_log_impl") func rawOSLog()\npublic func f() { rawOSLog() }\n', UNIFIED),
    refused("refuses vsyslog", 'import Darwin\n\npublic func f() { vsyslog(3, "x", getVaList([])) }\n'),
    refused("refuses a write to stderr", 'import Darwin\n\npublic func f() { fputs("x", stderr) }\n'),
    refused("refuses a write to stdout", 'import Darwin\n\npublic func f() { fputs("x", stdout) }\n'),
    refused("refuses putchar_unlocked", "import Darwin\n\npublic func f() { _ = putchar_unlocked(65) }\n"),
    refused("refuses puts", 'import Darwin\n\npublic func f() { puts("x") }\n'),
    refused("refuses vprintf", 'import Darwin\n\npublic func f() { vprintf("x", getVaList([])) }\n'),
    refused("refuses write to a descriptor", "import Darwin\n\npublic func f() { _ = write(2, nil, 0) }\n"),
    refused("refuses perror", 'import Darwin\n\npublic func f() { perror("x") }\n'),
    refused("refuses CFShow", "import CoreFoundation\n\npublic func f() { CFShow(nil) }\n"),
    refused("refuses a standard stream's file handle",
            "import Foundation\n\npublic func f() { FileHandle.standardError.write(Data()) }\n"),
    refused("refuses dlsym", 'import Darwin\n\npublic func f() { _ = dlsym(nil, "NSLog") }\n', LOOKS_UP),
    refused("refuses dlopen", "import Darwin\n\npublic func f() { _ = dlopen(nil, 0) }\n", LOOKS_UP),
    refused("refuses a selector built from a string",
            'import Foundation\n\npublic func f() { _ = NSSelectorFromString("x") }\n', LOOKS_UP),
    refused("refuses performSelector",
            'import Foundation\n\npublic func f() { _ = NSObject().perform(Selector(("description"))) }\n'),
    refused("refuses MetricKit's signpost",
            "import MetricKit\n\npublic func f() {\n"
            '    mxSignpost(.event, log: MXMetricManager.makeLogHandle(category: "c"),'
            ' name: "n") }\n'),
    refused("refuses Combine's print operator",
            "import Combine\n\npublic func f() -> AnyCancellable { Just(1).print().sink { _ in } }\n"),
    refused("refuses SwiftUI's change printer", "import SwiftUI\n\npublic func f() { Text._printChanges() }\n"),
    refused("refuses Logger", 'import os\n\npublic func f() { Logger().info("x") }\n', UNIFIED),
    refused("refuses os_log", 'import os\n\npublic func f() { os_log("x") }\n', UNIFIED),
    refused("refuses OSSignposter", "import os\n\npublic func f() { _ = OSSignposter() }\n", UNIFIED),
    refused("refuses Logger through OSLog", 'import OSLog\n\npublic func f() { Logger().info("x") }\n', UNIFIED),
    refused("refuses Logger through a module that re-exports os",
            'import MetricKit\n\npublic func f() { Logger().info("x") }\n', UNIFIED),
    refused("refuses a private import of os outside the sink",
            'private import os\n\npublic func f() { Logger().info("x") }\n', UNIFIED),
    refused("refuses a Logger in a type position",
            "import os\n\npublic struct Holder {\n    var logger: Logger?\n    public init() { logger = nil }\n}\n",
            UNIFIED),
    refused("refuses a Logger handed out as Any", "import os\n\npublic func f() -> Any { Logger() }\n", UNIFIED),
    refused("refuses Logger in the vendored reader", 'import os\n\npublic func f() { Logger().info("x") }\n',
            UNIFIED, target="PayabliCardReaderCore"),
    refused("refuses Logger in Core outside the sink", 'import os\n\npublic func f() { Logger().info("x") }\n',
            UNIFIED, target="PayabliSDKCore"),
    refused("refuses a file named for the sink in another target",
            'import os\n\npublic func f() { Logger().info("x") }\n', UNIFIED, file="UnifiedLogSink.o"),
    refused("reads a target the check does not name", 'public func f() { print("x") }\n',
            target="PayabliSDKNew"),
    refused("reads a target whose name ends in Tests but is not a test bundle",
            'public func f() { print("x") }\n', target="PayabliSDKNewTests"),
    refused("reads code only a Release device build compiles", 'public func f() { print("x") }\n',
            configurations=("Release-iphoneos",)),
    refused("reads code only a Release simulator build compiles", 'public func f() { print("x") }\n',
            configurations=("Release-iphonesimulator",)),
    refused("reads code only a Debug build compiles", 'public func f() { print("x") }\n',
            configurations=("Debug-iphonesimulator",)),
    allowed("does not read x86_64, whose calls name no selector", 'public func f() { print("x") }\n', arch="x86_64"),
    allowed("allows a register variant of a release, which the allowed list does not name",
            "import Foundation\n\npublic func f() -> Any {\n    NotificationCenter.default.addObserver("
            'forName: Notification.Name("x"), object: nil, queue: nil) { _ in }\n}\n'),
    refused("refuses a C function the allowed list does not name",
            '@_silgen_name("putwchar") func wide(_ c: Int32) -> Int32\npublic func f() { _ = wide(65) }\n', UNLISTED),
    refused("refuses a method looked up by name with no listed selector",
            "import Foundation\n\npublic func f() {\n"
            '    let h = (NSClassFromString("NSFileHandle") as AnyObject)\n'
            '        .value(forKey: "fileHandleWithStandardError")\n'
            '    (h as AnyObject).write("x".data(using: .utf8)!)\n}\n', UNLISTED),
    refused("refuses a module the check has not measured",
            "import System\n\npublic func f() { _ = try? FileDescriptor.standardError.writeAll([65]) }\n", MODULE),
    refused("refuses DispatchIO, whose class the allowed list does not name",
            "import Dispatch\n\npublic func f() {\n"
            "    DispatchIO.write(toFileDescriptor: 2, data: .empty, runningHandlerOn: .main) { _, _ in }\n}\n",
            UNLISTED),
    refused("refuses a view's _logChanges",
            "import SwiftUI\n\npublic struct V: View {\n    public var body: some View {\n"
            "        let _ = Self._logChanges()\n        Text(\"x\")\n    }\n}\n"),
    refused("refuses a conformance outside the vocabulary files",
            SUBSTRING_CONFORMANCE,
            VOCABULARY),
    refused("refuses a member whose own where clause makes it the message's",
            CORE_IMPORT + "extension StringInterpolationProtocol {\n"
            "    package mutating func appendInterpolation(leak value: some Any)\n"
            "        where Self == PayabliLogMessage.StringInterpolation {}\n}\n", VOCABULARY),
    refused("refuses a member of an extension constrained to loggable values",
            CORE_IMPORT + "extension Optional where Wrapped: PayabliLoggable {\n    package var mark: Int { 1 }\n}\n",
            VOCABULARY),
    refused("refuses a function whose where clause names the message",
            CORE_IMPORT + "package func f<T>(_ value: T) where T == PayabliLogMessage {}\n", VOCABULARY),
    allowed("allows a function over loggable values outside the vocabulary files",
            CORE_IMPORT + "package func f(_ value: some PayabliLoggable) -> PayabliLogMessage { \"\\(value)\" }\n"),
    allowed("allows a parameter labelled logDescription outside the vocabulary files",
            CORE_IMPORT + "package func f(logDescription value: Int) -> Int { value }\n"),
    allowed("allows a generic type over loggable values outside the vocabulary files",
            CORE_IMPORT + "package struct Row<T: PayabliLoggable & Hashable>: Hashable {\n    var t: T\n"
            "    package init(_ t: T) { self.t = t }\n}\n"
            "package func row(_ r: Row<PayabliErrorType>) -> PayabliLogMessage { \"\\(r.t)\" }\n"),
    refused("refuses a private type's conformance",
            CORE_IMPORT + 'private struct Token: PayabliLoggable {\n    var logDescription: String { "t" }\n}\n'
            "public func f() -> Any { Token() }\n", VOCABULARY),
    refused("refuses a conditional conformance",
            CORE_IMPORT + "extension Optional: PayabliLoggable where Wrapped == String {\n"
            '    public var logDescription: String { self ?? "" }\n}\n', VOCABULARY),
    refused("refuses a conditional conformance with a package member, as a review spelled it",
            CORE_IMPORT + "extension Optional: PayabliLoggable where Wrapped == String { "
            'package var logDescription: String { self ?? "" } }\n', VOCABULARY),
    refused("refuses a conditional conformance whose where clause spans lines",
            CORE_IMPORT + "extension Optional: PayabliLoggable\n    where\n    Wrapped == String\n{\n"
            '    public var logDescription: String { self ?? "" }\n}\n', VOCABULARY),
    refused("refuses a conformance through a typealias",
            CORE_IMPORT + "typealias Loggable = PayabliLoggable\n"
            "extension Substring: Loggable {\n    public var logDescription: String { String(self) }\n}\n", VOCABULARY),
    refused("refuses a conformance through a composition",
            CORE_IMPORT + "package typealias Both = PayabliLoggable & Sendable\n"
            'public struct Note: Both {\n    public var logDescription: String { "n" }\n}\n', VOCABULARY),
    refused("refuses a nested type's conformance",
            CORE_IMPORT + "public enum Outer {\n    public struct Inner: PayabliLoggable {\n"
            '        public var logDescription: String { "i" }\n    }\n}\n', VOCABULARY),
    refused("refuses a generic type's constrained conformance",
            CORE_IMPORT + "extension Array: PayabliLoggable where Element == String {\n"
            '    public var logDescription: String { joined() }\n}\n', VOCABULARY),
    refused("refuses a logDescription given by a constrained protocol extension",
            CORE_IMPORT + "extension PayabliLoggable where Self: StringProtocol {\n"
            "    package var logDescription: String { String(self) }\n}\n", VOCABULARY),
    refused("refuses a logDescription in an extension constrained to a function type",
            "extension Array where Element == () -> Void {\n"
            '    public var logDescription: String { "f" }\n}\n', VOCABULARY),
    refused("refuses an interpolation added to a protocol constrained to the message's",
            CORE_IMPORT + "extension StringInterpolationProtocol\n"
            "    where Self == PayabliLogMessage.StringInterpolation {\n"
            "    mutating func appendInterpolation(_ value: String) {}\n}\n"
            'public func f(_ token: String) -> PayabliLogMessage { "bearer \\(token)" }\n', VOCABULARY),
    refused("refuses a logDescription renamed with @abi in a constrained protocol extension",
            CORE_IMPORT + "extension PayabliLoggable where Self == PayabliErrorType {\n"
            '    @abi(var zzz: String) package var logDescription: String { "x" }\n}\n', VOCABULARY),
    refused("refuses an initializer added to a protocol constrained to the message",
            CORE_IMPORT + "extension ExpressibleByStringInterpolation where Self == PayabliLogMessage {\n"
            '    public init(raw: String) { self.init(stringLiteral: "") }\n}\n', VOCABULARY),
    refused("refuses a static member added to a protocol constrained to the message",
            CORE_IMPORT + "extension ExpressibleByStringLiteral where Self == PayabliLogMessage {\n"
            '    static func wrap(_ text: String) -> Self { "" }\n}\n', VOCABULARY),
    refused("refuses a member added to the loggable protocol constrained to one type",
            CORE_IMPORT + "extension PayabliLoggable where Self == PayabliErrorType {\n"
            '    static func wrap(_ text: String) -> String { text }\n}\n', VOCABULARY),
    allowed("allows a type whose name starts with a vocabulary type's",
            "public struct PayabliLogMessages {\n    public init() {}\n}\n", target="PayabliSDKCore"),
    refused("refuses _replPrintLiteralString", 'public func f(_ text: String) { _replPrintLiteralString(text) }\n'),
    refused("refuses _replDebugPrintln", "public func f(_ value: Int) { _replDebugPrintln(value) }\n"),
    refused("refuses String._dump", "public func f(_ text: String) { text._dump() }\n"),
    refused("refuses a selector's type, which an opened literal existential needs",
            "import ObjectiveC\n\npublic func f(_ value: Any) -> Bool { value is Selector }\n", FOUND_BY_NAME),
    refused("refuses a literal initializer called through its protocol",
            "public func make<T: ExpressibleByStringLiteral>(_ s: T.StringLiteralType) -> T { T(stringLiteral: s) }\n",
            FOUND_BY_NAME),
    allowed("allows a number literal in generic code", "public func double<T: Numeric>(_ x: T) -> T { x * 2 }\n"),
    refused("refuses a selector made through its literal conformance",
            "import ObjectiveC\n\n"
            "func make<T: ExpressibleByStringLiteral>(_: T.Type, _ s: T.StringLiteralType) -> T {\n"
            "    T(stringLiteral: s)\n}\npublic func f(_ name: String) -> Selector { make(Selector.self, name) }\n",
            FOUND_BY_NAME),
    refused("refuses a conformance through a refining protocol",
            CORE_IMPORT + "package protocol Printable: PayabliLoggable {}\n"
            "extension Int8: Printable {\n    public var logDescription: String { String(self) }\n}\n", VOCABULARY),
    refused("refuses an interpolation added outside the vocabulary files",
            CORE_IMPORT + "extension PayabliLogMessage.StringInterpolation {\n"
            "    public mutating func appendInterpolation(raw value: String) { appendLiteral(\"\") }\n}\n", VOCABULARY),
    refused("refuses a private interpolation added outside the vocabulary files",
            CORE_IMPORT + "private extension PayabliLogMessage.StringInterpolation {\n"
            "    mutating func appendInterpolation(raw value: String) { appendLiteral(\"\") }\n}\n"
            "public func f(_ text: String) -> PayabliLogMessage { \"\\(raw: text)\" }\n", VOCABULARY),
    refused("refuses a logDescription declared outside the vocabulary files",
            'public struct Card {\n    public var logDescription: String { "4111" }\n}\n', VOCABULARY,
            target="PayabliSDKTapToPay"),
    refused("refuses a vocabulary file's name in another target",
            SUBSTRING_CONFORMANCE,
            VOCABULARY, file="PayabliLogMessage.o"),
    refused("refuses a message built from a runtime string",
            CORE_IMPORT + "public func f(_ text: String) -> PayabliLogMessage { PayabliLogMessage(unchecked: text) }\n",
            MEMBER),
    refused("refuses fputs to a file it is handed",
            "import Darwin\n\npublic func f(_ file: UnsafeMutablePointer<FILE>) { fputs(\"x\", file) }\n"),
    refused("refuses stderr by its C name",
            "import Darwin\n\npublic func f() -> UnsafeMutablePointer<FILE>? { __stderrp }\n"),
    refused("refuses stderr handed out", "import Darwin\n\npublic func f() -> UnsafeMutablePointer<FILE> { stderr }\n"),
    refused("refuses a file handle opened on a descriptor",
            "import Foundation\n\npublic func f() -> FileHandle { FileHandle(fileDescriptor: 2) }\n"),
    refused("refuses writing through a file handle it is handed",
            "import Foundation\n\npublic func f(_ handle: FileHandle) throws {\n"
            "    try handle.write(contentsOf: Data())\n}\n"),
    refused("refuses a conformance whose implementation is elsewhere",
            CORE_IMPORT + "extension Amount: @retroactive PayabliLoggable {}\n", VOCABULARY),
    refused("refuses a static member added outside the vocabulary files",
            CORE_IMPORT + 'extension PayabliLogMessage {\n    public static var blank: PayabliLogMessage { "" }\n}\n',
            VOCABULARY),
    allowed("allows a message from a literal with interpolation, joined and read",
            CORE_IMPORT + "public func f(_ count: Int) -> String {\n"
            '    let message: PayabliLogMessage = "n \\(count)"\n'
            '    return (message + "m").rendered\n}\n'),
    allowed("allows an interpolated vocabulary value",
            CORE_IMPORT + 'public func f() -> PayabliLogMessage { "e \\(PayabliErrorType.failed)" }\n'),
    allowed("allows a writer in a test bundle", 'public func f() { print("x") }\n',
            folder="PayabliSDKPayInTests-p.build"),
    allowed("allows a writer in the test fixtures", 'public func f() { print("x") }\n',
            folder="PayabliSDKTestUtils-t.build"),
    allowed("allows a writer in a test bundle whose folder has no suffix", 'public func f() { print("x") }\n',
            folder="PayabliSDKPayInTests.build"),
    allowed("allows a writer in the test fixtures whose folder has no suffix", 'public func f() { print("x") }\n',
            folder="PayabliSDKTestUtils.build"),
    refused("refuses print in a target whose folder has no suffix", 'public func f() { print("x") }\n',
            folder="PayabliSDKPayIn.build"),
    allowed("allows a function of the SDK's whose name contains print",
            CORE_IMPORT + "public func f() { printReceipt() }\n"),
    allowed("allows a class looked up by its name",
            'import Foundation\n\npublic func f() -> Bool { NSClassFromString("X") != nil }\n'),
    allowed("allows the stub for an initializer a view does not override",
            "import UIKit\n\npublic final class Field: UIView {\n    public init() { super.init(frame: .zero) }\n"
            "    public required init?(coder: NSCoder) { nil }\n}\n"),
    refused("refuses a super call with a selector the allowed list does not name",
            "import Foundation\n\npublic final class Copier: NSObject {\n"
            "    override public func copy() -> Any { super.copy() }\n}\n", UNLISTED),
    refused("refuses a #selector the allowed list does not name",
            "import Foundation\n\npublic func f() -> Selector { #selector(NSObject.copy) }\n", UNLISTED),
    allowed("allows a super call with a listed selector",
            "import Foundation\n\npublic final class Plain: NSObject {\n"
            "    override public init() { super.init() }\n}\n"),
    allowed("allows a send through objc_msgSend whose selectors are listed",
            "import Foundation\n\npublic func f(_ value: NSNumber) -> Bool { value.boolValue }\n",
            language="swift-no-stubs"),
    refused("refuses a send through objc_msgSend with a selector the list does not name",
            "import Foundation\n\npublic func f(_ value: NSObject) -> Any { value.copy() }\n", UNLISTED,
            language="swift-no-stubs"),
    refused("refuses a send through objc_msgSend with no selector read",
            "extern void send(void) __asm__(\"_objc_msgSend\");\nvoid f(void) { send(); }\n", LOOKS_UP,
            language="c"),
    allowed("allows a register variant of a Swift retain and release",
            "extern void retain(void) __asm__(\"_swift_retain_x20\");\n"
            "extern void release(void) __asm__(\"_swift_release_x8\");\nvoid f(void) { retain(); release(); }\n",
            language="c"),
    refused("refuses a Swift retain variant of another shape",
            "extern void retain(void) __asm__(\"_swift_retain_xN\");\nvoid f(void) { retain(); }\n", UNLISTED,
            language="c"),
    refused("refuses a superclass send whose selectors cannot be read",
            "extern void send(void) __asm__(\"_objc_msgSendSuper2\");\nvoid f(void) { send(); }\n",
            "no selector was read", language="c"),
    refused("refuses DispatchIO reached through a class found by its name",
            "import Dispatch\nimport Foundation\n\npublic func f() {\n"
            '    guard let io = NSClassFromString("OS_dispatch_io") as Any as? DispatchIO.Type else { return }\n'
            "    io.write(toFileDescriptor: 2, data: .empty, runningHandlerOn: .main) { _, _ in }\n}\n"),
    refused("refuses a type found by its mangled name, such as the standard output stream's",
            'public func f() -> Any.Type? { _typeByName("s7_StdoutV") }\n', FOUND_BY_NAME),
    refused("refuses a selector made from a runtime string",
            "import ObjectiveC\n\npublic func f(_ name: String) -> Selector { Selector(name) }\n",
            FOUND_BY_NAME),
    refused("refuses a selector made from a string literal",
            'import ObjectiveC\n\npublic func f() -> Selector { Selector(stringLiteral: "x") }\n',
            FOUND_BY_NAME),
    refused("refuses the unified log's module whatever the name prints",
            "import os\n\npublic func f() -> Any { OSLog.default }\n", UNIFIED),
    allowed("allows the listed files to read an error's domain",
            CORE_IMPORT + "public func f(_ e: any Error) -> ErrorDomain { ErrorDomain(of: e) }\n",
            folder=TAP_FOLDER, file="ErrorSummary.o"),
    refused("refuses another file reading an error's domain",
            CORE_IMPORT + "public func f(_ e: any Error) -> ErrorDomain { ErrorDomain(of: e) }\n", ONLY),
    allowed("allows any file to make a route from a literal and read its path",
            CORE_IMPORT + 'public func f() -> String { let r: RouteTemplate = "/a"; return r.path }\n'),
    refused("refuses a route member the rules do not list",
            CORE_IMPORT + 'public func f() -> Int { let r: RouteTemplate = "/a"; return r.count }\n', UNLISTED_MEMBER),
    refused("refuses a static route member the rules do not list",
            CORE_IMPORT + "public func f() -> Int { RouteTemplate.depth }\n", UNLISTED_MEMBER),
    refused("refuses a code's text read directly", CORE_IMPORT + "public func f(_ c: ResponseCode) -> Int {\n"
            "    c.logDescription.count\n}\n", UNLISTED_MEMBER),
    refused("refuses another file decoding a response code", decoding("ResponseCode"), DECODED),
    refused("refuses another file decoding the envelope", decoding("PayabliV2Envelope<Int>"), DECODED),
    refused("refuses another file decoding a decline", decoding("PayabliDeclineError"), DECODED),
    refused("refuses another file decoding a transaction id", decoding("TransactionId"), DECODED),
    refused("refuses another file decoding the opening's answer", decoding("InitiateData"), DECODED),
    refused("refuses another file decoding a type of its own that holds a code",
            TAP_IMPORT + "struct Box: Decodable {\n    let code: ResponseCode\n}\n\n"
            "public func f(_ d: Data) -> Bool { (try? JSONDecoder().decode(Box.self, from: d)) != nil }\n", DECODED),
    allowed("allows the envelope's decoding file to decode it", decoding("PayabliV2Envelope<Int>"),
            folder="PayabliSDKCore-t.build", file="PayabliV2Decoding.o"),
    refused("refuses a file listed for another rule decoding a code", decoding("ResponseCode"), DECODED,
            folder=TAP_FOLDER, file="AppAttestService+Requests.o"),
    allowed("allows the reader to parse a card network and a state",
            TAP_IMPORT + "public func f(_ s: String?) -> Bool {\n"
            "    CardNetwork(parsing: s) == .visa || ReaderTransactionState(parsing: s) == .captured\n}\n",
            folder=TAP_FOLDER, file="FiservCardReader.o"),
    refused("refuses another file parsing a card network",
            TAP_IMPORT + "public func f(_ s: String?) -> Bool { CardNetwork(parsing: s) == .visa }\n", ONLY),
    refused("refuses another file parsing a reader state",
            TAP_IMPORT + "public func f(_ s: String?) -> Bool { ReaderTransactionState(parsing: s) == .captured }\n",
            ONLY),
    allowed("allows the charge to build a field presence",
            TAP_IMPORT + "public func f() -> CustomerFieldPresence {\n"
            "    CustomerFieldPresence(field: .email, isSet: true)\n}\n",
            folder=TAP_FOLDER, file="PayabliTTP+Charge.o"),
    refused("refuses a mirror of its own on a loggable type",
            TAP_IMPORT + "extension CardNetwork: CustomReflectable {\n"
            "    public var customMirror: Mirror { Mirror(self, children: [:]) }\n}\n", OWN_MIRROR),
    refused("refuses a leaf mirror of its own on a loggable type",
            TAP_IMPORT + "extension CardNetwork: CustomLeafReflectable {\n"
            "    public var customMirror: Mirror { Mirror(self, children: [:]) }\n}\n", OWN_MIRROR),
    allowed("allows a mirror of its own on a type that is not loggable",
            TAP_IMPORT + "public struct Secret: CustomReflectable {\n"
            "    public var customMirror: Mirror { Mirror(self, children: [:]) }\n}\n"),
    refused("refuses another file building a field presence",
            TAP_IMPORT + "public func f() -> CustomerFieldPresence {\n"
            "    CustomerFieldPresence(field: .email, isSet: true)\n}\n",
            ONLY),
    refused("refuses another file building a response",
            "import Foundation\n" + CORE_IMPORT + "public func f() -> PayabliResponse {\n"
            "    PayabliResponse(statusCode: 1, headers: [:], body: Data())\n}\n",
            ONLY),
    allowed("allows the pay-in error to build a response without a body",
            CORE_IMPORT + "public func f() -> PayabliResponse { .withoutBody(statusCode: 402) }\n",
            folder="PayabliSDKPayIn-t.build", file="PayabliPayInError.o"),
    refused("refuses another file building a response without a body",
            CORE_IMPORT + "public func f() -> PayabliResponse { .withoutBody(statusCode: 402) }\n", ONLY),
    allowed("allows any file to read a response",
            CORE_IMPORT + "public func f(_ r: PayabliResponse) -> Int { r.statusCode }\n"),
    allowed("allows ordinary Foundation work",
            "import Foundation\n\npublic func f() throws -> Any {\n    let lock = NSLock()\n    lock.lock()\n"
            "    defer { lock.unlock() }\n    _ = URLSession(configuration: .ephemeral)\n"
            '    return try JSONSerialization.jsonObject(with: Data("{}".utf8))\n}\n'),
]

# Each name the check refuses, written out here rather than read from it, so a name dropped from the check fails.
C_NAMES = [
    "NSLog", "NSLogv", "CFLog", "CFLogv", "syslog", "vsyslog", "puts", "putc", "putchar", "putc_unlocked",
    "putchar_unlocked", "printf", "vprintf", "fprintf", "vfprintf", "fputs", "fputc", "fwrite", "perror", "CFShow",
    "CFShowStr", "write", "pwrite", "writev", "dprintf", "vdprintf", "fdopen", "funopen", "__stdoutp", "__stderrp",
    "syscall", "__syscall", "OBJC_CLASS_$_NSFileHandle",
]
C_PREFIXED = ["asl_log", "_simple_asl_log", "_CFLogvEx2", "swift_reportError", "_swift_stdlib_reportFatalError",
              "objc_msgSend$performSelector:withObject:"]
C_VARIANTS = ["fputs$UNIX2003", "syslog$DARWIN_EXTSN", "write$NOCANCEL", "dprintf$INODE64", "vsyslog$1050"]
LOOKUP_NAMES = [
    "dlsym", "dlvsym", "dlopen", "NSAddressOfSymbol", "NSLookupSymbolInImage", "NSLookupAndBindSymbol",
    "CFBundleGetFunctionPointerForName", "CFBundleGetFunctionPointersForNames", "CFBundleGetDataPointerForName",
    "CFBundleGetDataPointersForNames", "NSSelectorFromString", "sel_registerName", "sel_getUid", "objc_getClass",
    "objc_lookUpClass", "objc_getRequiredClass", "objc_msgSend",
]
UNIFIED_NAMES = ["os_log_create", "os_signpost_enabled", "_os_activity_create", "os_trace_info_enabled",
                 "os_state_add_handler"]
# Each Swift name with one symbol the iOS SDK exports for it, so each name is shown to be real.
SWIFT_SYMBOLS = {
    "Swift.print": "$ss5print_9separator10terminator2toyypd_S2Sxzts16TextOutputStreamRzlF",
    "Swift.debugPrint": "$ss10debugPrint_9separator10terminator2toyypd_S2Sxzts16TextOutputStreamRzlF",
    "Swift.dump": "$ss4dump_2to4name6indent8maxDepth0E5Itemsxx_q_zSSSgS3its16TextOutputStreamR_r0_lF",
    "Swift._print_unlocked": "$ss15_print_unlockedyyx_q_zts16TextOutputStreamR_r0_lF",
    "Swift._debugPrint_unlocked": "$ss20_debugPrint_unlockedyyx_q_zts16TextOutputStreamR_r0_lF",
    "Foundation.NSLog": "$s10Foundation5NSLogyySS_s7CVarArg_pdtF",
    "Darwin.stdout": "$s6Darwin6stdoutSpySo7__sFILEVGvM",
    "Darwin.stderr": "$s6Darwin6stderrSpySo7__sFILEVGvM",
    "MetricKit.mxSignpost": "$s9MetricKit10mxSignpost_3dso3log4name10signpostID__ySo03os_H7_type_ta_SVSo03OS_j1_F0Cs1"
                            "2StaticStringV0J0010OSSignpostI0VALSays7CVarArg_pGtF",
    "SwiftUI.View._printChanges": "$s7SwiftUI4ViewPAAE13_printChangesyyFZ",
    "SwiftUI.ViewModifier._printChanges": "$s7SwiftUI12ViewModifierPAAE13_printChangesyyFZ",
    "SwiftUI.ViewModifier._logChanges": "$s7SwiftUI12ViewModifierPAAE11_logChangesyyFZ",
    "Combine.Publishers.Print": "$s7Combine10PublishersO5PrintV6prefixSSvg",
    "__C.NSFileHandle": "$sSo12NSFileHandleC10FoundationE10AsyncBytesV04makeD8IteratorAE0G0VyF",
}
SWIFT_NAMES = list(SWIFT_SYMBOLS)


def bound(name: str) -> str:
    return f'@_silgen_name("{name}") func probe()\npublic func f() {{ probe() }}\n'


def named_in_c(symbol: str) -> str:
    """Return C that calls `symbol` by its exact name. Swift cannot bind a standard library function by its mangled
    name with another signature: the compiler stops. C names any symbol, as a C file in a target would.

    - Parameter symbol: a symbol, without its Mach-O underscore.
    - Returns: the C source.
    """
    return f'extern void probe(void) __asm__("_{symbol}");\nvoid f(void) {{ probe(); }}\n'


def names_its_symbol(name: str, symbol: str) -> bool:
    text = subprocess.run(["xcrun", "swift-demangle", "--compact", symbol], capture_output=True, text=True, check=True,
                          timeout=60).stdout
    return bool(re.search(rf"(?<![\w.]){re.escape(name)}(?=[(<.\s]|$)", text))


def generated_cases() -> list[Case]:
    cases = [refused(f"refuses {name} bound by its symbol name", bound(name)) for name in C_NAMES + C_PREFIXED]
    cases += [refused(f"refuses the Darwin variant {name}", bound(name)) for name in C_VARIANTS]
    cases += [refused(f"refuses {name}", bound(name), LOOKS_UP) for name in LOOKUP_NAMES]
    cases += [refused(f"refuses {name} outside the sink", bound(name), UNIFIED) for name in UNIFIED_NAMES]
    cases += [Case(f"refuses {name} through {symbol}", named_in_c(symbol), WRITES, language="c")
              for name, symbol in SWIFT_SYMBOLS.items()]
    # `nm` writes `<object>: <symbol>`, and a symbol may hold `: ` itself, so the refusal must name it whole.
    cases.append(Case("refuses a symbol holding a colon and a space, named whole", named_in_c("probe: colon"),
                      "calls _probe: colon, which", language="c"))
    return cases


SHORT_DEMANGLER = """#!/bin/sh
if [ "$1" = swift-demangle ] && [ "$2" = --compact ]; then
    /usr/bin/xcrun "$@" | sed '$d'
else
    exec /usr/bin/xcrun "$@"
fi
"""


# A demangler whose tree indents its first `Identifier` line at depth three by one space too few.
ODD_TREE_DEMANGLER = """#!/bin/sh
if [ "$1" = swift-demangle ] && [ "$2" = --tree-only ]; then
    /usr/bin/xcrun "$@" | awk '!done && /^      kind=Identifier/ { sub(/^      /, "     "); done = 1 } { print }'
else
    exec /usr/bin/xcrun "$@"
fi
"""


def marking_nm(pattern: str, suffix: str) -> str:
    """Return an `xcrun` that lists, beside each defined symbol ending in `pattern`, that symbol with `suffix` added.

    - Parameter pattern: an awk pattern the end of a raw symbol matches.
    - Parameter suffix: the mangled marker added, such as `Tm` for a merged copy.
    - Returns: the script.
    """
    return ("#!/bin/sh\nif [ \"$1\" = nm ] && [ \"$4\" = -U ]; then\n"
            f"    /usr/bin/xcrun \"$@\" | awk '{{ print }} /{pattern}$/ {{ print $0 \"{suffix}\" }}'\n"
            "else\n    exec /usr/bin/xcrun \"$@\"\nfi\n")


def adding_nm(object_name: str, symbol: str) -> str:
    """Return an `xcrun` that lists one more defined symbol for one object.

    - Parameter object_name: the object's file name, without `.o`.
    - Parameter symbol: the raw symbol added.
    - Returns: the script.
    """
    return ("#!/bin/sh\nif [ \"$1\" = nm ] && [ \"$4\" = -U ]; then\n"
            f"    /usr/bin/xcrun \"$@\" | awk '{{ print }} !done && /{object_name}\\.o: / "
            f"{{ sub(/: .*/, \"\"); print $0 \": {symbol}\"; done = 1 }}'\n"
            "else\n    exec /usr/bin/xcrun \"$@\"\nfi\n")


# Each marker the demangler writes before a function a symbol is a form of: its mangled suffix and its text.
MARKERS = (("Tm", "merged "), ("To", "@objc "), ("TO", "@nonobjc "), ("Tu", "async function pointer to "),
           ("TQ0_", "(1) await resume partial function for "), ("TY0_", "(1) suspend resume partial function for "),
           ("Td", "super "), ("TD", "dynamic "), ("Twb", "back deployment thunk for "),
           ("TwB", "back deployment fallback for "))
INTERPOLATION_SYMBOL = "LogMessageV19StringInterpolationV06appendF0[A-Za-z0-9_]*F"
# The vocabulary file's own text, after its import.
VOCABULARY_TAIL = BASE["PayabliSDKTapToPay"]["LoggableVocabularies.swift"].removeprefix("\nimport PayabliSDKCore\n")
ANY_PROBE = "extension CardNetwork {\n    public static func probe() -> Any { 1 }\n}\n"


@dataclass
class TreeCase:
    label: str
    refused: str | None
    sink_object: str = "base"
    omit: str | None = None
    sink_text: str | None = "real"
    message_text: str | None = "real"
    configurations: tuple[str, ...] = CONFIGURATIONS
    allowed_file: bool = True
    xcrun: str | None = None
    garbage: bool = False
    vocabulary: str | None = None
    source: str | None = None
    source_path: str = "Sources/PayabliSDKPayIn/Bound.swift"
    message: str | None = None
    message_file: str = "PayabliLogMessage.swift"
    # Other objects of the core the message's compile also places, so they are read as built beside the change.
    message_objects: tuple[str, ...] = ()
    caller: str | None = None
    caller_file: str = "Caller"
    caller_target: str = "PayabliSDKPayIn"
    # The source a target's output file map names for an object, as `<target>/<file>.o` and a path under the root,
    # or under the target's build folder after `DERIVED/`; files and links written under the root; objects left out;
    # and a target folder written without a map.
    sources_of: tuple[tuple[str, str], ...] = ()
    files: tuple[tuple[str, str], ...] = ()
    links: tuple[tuple[str, str], ...] = ()
    drop: tuple[str, ...] = ()
    no_map: str | None = None


TREE_CASES = [
    TreeCase("passes a tree with no probe", None),
    TreeCase("refuses a sink whose text changed", "its text is not the one", sink_text="import os\n"),
    TreeCase("refuses a repository with no sink", "its text is not the one", sink_text=None),
    TreeCase("refuses a message file with one byte changed",
             f"{MESSAGE_SOURCE}: error: its text is not the one", message_text="edited"),
    TreeCase("refuses a repository with no message file", f"{MESSAGE_SOURCE}: error: its text is not the one",
             message_text=None),
    TreeCase("refuses a build with a shipped target missing", "Debug-iphonesimulator PayabliSDKTelemetry",
             omit="PayabliSDKTelemetry"),
    TreeCase("refuses a build with no sink object", "Debug-iphonesimulator PayabliSDKCore/UnifiedLogSink.o",
             sink_object="none"),
    TreeCase("refuses a tree with no Release device build", "no objects for Release-iphoneos",
             configurations=("Debug-iphonesimulator", "Release-iphonesimulator")),
    TreeCase("refuses a tree with no Release simulator build", "no objects for Release-iphonesimulator",
             configurations=("Debug-iphonesimulator", "Release-iphoneos")),
    TreeCase("refuses a tree with no Debug build", "no objects for Debug-iphonesimulator",
             configurations=("Release-iphoneos", "Release-iphonesimulator")),
    TreeCase("refuses a repository with no allowed list", f"{ALLOWED_FILE} is missing", allowed_file=False),
    TreeCase("refuses a demangler that answers short", "the demangler returned", xcrun=SHORT_DEMANGLER),
    TreeCase("refuses an object nm cannot read", "exited", garbage=True),
    TreeCase("refuses @_silgen_name in the sources", BOUND, source='@_silgen_name("putwchar") func wide()\n'),
    TreeCase("refuses @_cdecl in the sources", BOUND, source='@_cdecl("named") public func f() {}\n'),
    TreeCase("refuses @c with a NUL after its @", BOUND, source='@\0c(named) public func f() {}\n'),
    TreeCase("refuses @_extern in the sources", BOUND, source='@_extern(c, "putwchar") func wide()\n'),
    TreeCase("refuses @c in the sources", BOUND, source="@c(named) public func f() {}\n"),
    TreeCase("refuses a binding in a nested folder of the vendored source", BOUND,
             source='@_silgen_name("putwchar") func wide()\n',
             source_path="ThirdParty/PayabliCardReaderCoreSource/Sources/Deep/Bound.swift"),
    TreeCase("refuses a binding named in a comment", BOUND, source="// @_silgen_name\n"),
    TreeCase("allows @code in a comment", None, source="/// See @code here\n"),
    TreeCase("refuses @abi in the sources", BOUND, source="@abi(func g()) public func f() {}\n"),
    TreeCase("refuses @_implements in the sources", BOUND,
             source="struct S: Equatable {\n    @_implements(Equatable, ==(_:_:))\n"
             "    static func same(_ a: S, _ b: S) -> Bool { true }\n}\n"),
    TreeCase("refuses @_dynamicReplacement in the sources", BOUND,
             source="@_dynamicReplacement(for: f()) func g() {}\n"),
    TreeCase("allows @ability in a comment", None, source="/// The @ability to log\n"),
    TreeCase("refuses the runtime's shims calling the initializer reporter", SHIMMED,
             source="import SwiftShims\n\npublic func f(_ secret: String) {\n    var text = secret\n"
             "    text.withUTF8 { b in\n        _swift_stdlib_reportUnimplementedInitializerInFile(\n"
             "            b.baseAddress!, Int32(b.count), b.baseAddress!, Int32(b.count), b.baseAddress!,\n"
             "            Int32(b.count), 1, 1, 0)\n    }\n}\n"),
    TreeCase("refuses an access-qualified import of another shims module", SHIMMED,
             source="internal import _SwiftConcurrencyShims\n"),
    TreeCase("refuses a shims module named in a comment", SHIMMED, source="// SwiftShims\n"),
    TreeCase("allows a word that starts with shims", None, source="let ShimsCount = 0\n"),
    TreeCase("refuses a type found by its mangled name in a context", RUNTIME_FOUND,
             source="public func f(_ name: UnsafePointer<UInt8>, _ count: UInt) -> Any.Type? {\n"
             "    _getTypeByMangledNameInContext(name, count, genericContext: nil, genericArguments: nil)\n}\n"),
    TreeCase("refuses a type found by its mangled name in an environment", RUNTIME_FOUND,
             source="public func f(_ name: UnsafePointer<UInt8>, _ count: UInt) -> Any.Type? {\n"
             "    Swift.`_getTypeByMangledNameInEnvironment`(\n"
             "        name, count, genericEnvironment: nil, genericArguments: nil)\n}\n"),
    TreeCase("refuses a builtin literal initializer", BUILT,
             source="public func f(_ s: Unicode.Scalar) -> StaticString {\n"
             "    StaticString(_builtinUnicodeScalarLiteral: s.value._value)\n}\n"),
    TreeCase("allows a wrapped property's storage named _value or _rawValue", None,
             source="@propertyWrapper public struct Box {\n    public var wrappedValue: Int\n"
                    "    public init(wrappedValue: Int) { self.wrappedValue = wrappedValue }\n}\n"
                    "public struct Holder {\n    @Box var value: Int\n    @Box var rawValue: Int\n"
                    "    public init(_ start: Int) {\n        _value = Box(wrappedValue: start)\n"
                    "        _rawValue = Box(wrappedValue: start)\n    }\n}\n"),
    TreeCase("refuses a transparent function", INLINED, source="@_transparent public func f() {}\n"),
    TreeCase("refuses a function emitted into its client", INLINED,
             source="@_alwaysEmitIntoClient public func f() {}\n"),
    TreeCase("refuses a function always inlined", INLINED, source="@inline(__always) public func f() {}\n"),
    TreeCase("refuses the newer spelling of always inlined", INLINED, source="// @inline(always)\n"),
    TreeCase("allows a function never inlined", None, source="@inline(never) public func f() {}\n"),
    TreeCase("refuses an inline attribute split across lines", INLINED, source="@inline(\n    always\n) func f() {}\n"),
    TreeCase("refuses an inline attribute with a comment inside", INLINED,
             source="@inline(/* x */always) func f() {}\n"),
    TreeCase("refuses another package in the manifest", OTHER_SOURCE, source_path="Package.swift",
             source='dependencies: [.package(url: "https://example.com/a", from: "1.0.0")]\n'),
    TreeCase("refuses a macro target in the manifest", OTHER_SOURCE, source_path="Package.swift",
             source='.macro(name: "M", dependencies: [])\n'),
    TreeCase("refuses a build plugin in the manifest", OTHER_SOURCE, source_path="Package.swift",
             source='.plugin(name: "P", capability: .buildTool())\n'),
    TreeCase("refuses another package with a comment before its call", OTHER_SOURCE, source_path="Package.swift",
             source='dependencies: [.package /* dependency */ (url: "https://example.com/a", from: "1.0.0")]\n'),
    TreeCase("refuses a call after a line comment that opens a block", OTHER_SOURCE, source_path="Package.swift",
             source='// a /* b\n.package /* c */ (url: "https://example.com/a", from: "1.0.0")\n'),
    TreeCase("refuses a macro target with nested comments before its call", OTHER_SOURCE,
             source_path="Package.swift", source='.macro /* a /* b */ c */ (name: "M", dependencies: [])\n'),
    TreeCase("refuses another package named in backticks", OTHER_SOURCE, source_path="Package.swift",
             source='dependencies: [.`package`(url: "https://example.com/a", from: "1.0.0")]\n'),
    TreeCase("refuses a call after a string that holds two slashes", OTHER_SOURCE, source_path="Package.swift",
             source='let u = "https://example.com"; let d = [Package.Dependency.package /* x */ (url: u)]\n'),
    TreeCase("allows a word in a comment that ends before code", None, source="/* package */ public func f() {}\n"),
    TreeCase("refuses a dependency SwiftPM reads past a raw string", DEPENDS, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let s = #"\\"#\n'
                    'let package = Package(name: "P", dependencies: [.package /* c */ (path: "../dep")], '
                    'targets: [.target(name: "P")])\n'),
    TreeCase("refuses a dependency made through a function value", DEPENDS, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let p: (String) -> Package.Dependency = Package.Dependency.package\n'
                    'let package = Package(name: "P", dependencies: [p("../dep")], targets: [.target(name: "P")])\n'),
    TreeCase("refuses a dependency with a NUL before its call", DEPENDS, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", dependencies: [.package\0(path: "../dep")], '
                    'targets: [.target(name: "P")])\n'),
    TreeCase("refuses a plugin target and its use made through function values", PLUGIN_USE,
             source_path="Package.swift",
             source=MANIFEST_HEAD + "typealias T = Target\n"
                    'let use = T.PluginUsage.plugin as (String) -> T.PluginUsage\n'
                    "let mk = T.plugin as (String, T.PluginCapability, [T.Dependency], String?, [String], [String]?, "
                    "Bool) -> T\n"
                    'let package = Package(name: "P", targets: [.target(name: "P", plugins: [use("Gen")]), '
                    'mk("Gen", .buildTool(), [], nil, [], nil, false)])\n'),
    TreeCase("refuses a binary target", OTHER_TARGET, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", dependencies: '
                    '["B"]), .binaryTarget(name: "B", path: "B.xcframework")])\n'),
    TreeCase("refuses unsafe flags SwiftPM reads", UNSAFE, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let f = ["-Onone"]\nlet s: [SwiftSetting] = [SwiftSetting.unsafe' + 'Flags(f)]\n'
                    'let package = Package(name: "P", targets: [.target(name: "P", swiftSettings: s)])\n'),
    TreeCase("refuses a manifest SwiftPM cannot read", UNREADABLE, source_path="Package.swift",
             source="this is not a manifest\n"),
    TreeCase("allows a manifest with one source target", None, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", '
                    'path: "Sources/P")])\n'),
    TreeCase("refuses a source target named like a test bundle", TEST_NAMED, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "PayabliSDKNewTests", '
                    'path: "Sources/New")])\n'),
    TreeCase("refuses a target that names no path", NO_PATH, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P")])\n'),
    TreeCase("refuses an inline attribute with a space after the at sign", INLINED,
             source="@ inline(__always) func f() {}\n"),
    TreeCase("refuses a C binding with a space after the at sign", BOUND, source="@ c func g() {}\n"),
    TreeCase("refuses another package with a space after the dot", OTHER_SOURCE, source_path="Package.swift",
             source='dependencies: [. package(url: "https://example.com/a", from: "1.0.0")]\n'),
    TreeCase("refuses a call after a raw string the scan cannot model", OTHER_SOURCE, source_path="Package.swift",
             source='let s = #"\\"#\n.package /* x */ (url: "https://example.com/a", from: "1.0.0")\n'),
    TreeCase("refuses a target compiled from outside the source folders", ELSEWHERE, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", path: "Other")])\n'),
    TreeCase("refuses a target whose path climbs out of the source folders", CLIMBS, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", '
                    'path: "Sources/../Unscanned")])\n'),
    TreeCase("refuses a source target under the tests folder", SHIPPED_IN_TESTS, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", '
                    'path: "Tests/Production")])\n'),
    TreeCase("allows a test target under the tests folder", None, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.testTarget(name: "PTests", '
                    'path: "Tests/PTests")])\n'),
    TreeCase("allows a target under the source folders", None, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let package = Package(name: "P", targets: [.target(name: "P", '
                    'path: "Sources/P")])\n'),
    TreeCase("refuses the message compiled from a copy in another folder the rules read",
             f"ThirdParty/Core/Logging/PayabliLogMessage.swift, {NOT_PINNED}",
             sources_of=((MESSAGE_OBJECT, "ThirdParty/Core/Logging/PayabliLogMessage.swift"),),
             files=(("ThirdParty/Core/Logging/PayabliLogMessage.swift", "\n"),)),
    TreeCase("refuses the sink compiled from a folder no rule reads",
             f"Sources/../Elsewhere/Core/Logging/UnifiedLogSink.swift, {NOT_READ}",
             sources_of=((SINK_OBJECT, "Sources/../Elsewhere/Core/Logging/UnifiedLogSink.swift"),),
             files=(("Elsewhere/Core/Logging/UnifiedLogSink.swift", "\n"),)),
    TreeCase("refuses the message compiled from a second file of its name",
             f"Other/PayabliLogMessage.swift, {NOT_PINNED}",
             sources_of=((MESSAGE_OBJECT, "Sources/PayabliSDKCore/Other/PayabliLogMessage.swift"),),
             files=(("Sources/PayabliSDKCore/Other/PayabliLogMessage.swift", "\n"),)),
    TreeCase("allows the message's path spelled with a doubled slash", None,
             sources_of=((MESSAGE_OBJECT, "Sources//PayabliSDKCore/Logging/PayabliLogMessage.swift"),)),
    TreeCase("allows the sink's path spelled through a parent folder", None,
             sources_of=((SINK_OBJECT, "Sources/PayabliSDKCore/Models/../Logging/UnifiedLogSink.swift"),)),
    TreeCase("refuses a build that compiles no message", f"no objects for Debug-iphonesimulator {MESSAGE_OBJECT}",
             drop=(MESSAGE_OBJECT,)),
    TreeCase("refuses a source compiled through a linked folder", f"Linked/Hidden.swift, {NOT_READ}",
             sources_of=(("PayabliSDKPayIn/Form.o", "Sources/PayabliSDKPayIn/Linked/Hidden.swift"),),
             files=(("Elsewhere/Hidden.swift", "\n"),), links=(("Sources/PayabliSDKPayIn/Linked", "../../Elsewhere"),)),
    TreeCase("refuses a target with no output file map", "PayabliSDKPayIn has no one readable output file map",
             no_map="PayabliSDKPayIn-t.build"),
    TreeCase("allows the build's own resource accessor", None,
             sources_of=(("PayabliSDKCore/resource_bundle_accessor.o",
                          "DERIVED/DerivedSources/resource_bundle_accessor.swift"),)),
    TreeCase("refuses another generated source", f"DerivedSources/Injected.swift, {NOT_READ}",
             sources_of=(("PayabliSDKCore/Injected.o", "DERIVED/DerivedSources/Injected.swift"),)),
    TreeCase("refuses another target's resource accessor", f"DerivedSources/resource_bundle_accessor.swift, {NOT_READ}",
             sources_of=(("PayabliSDKCore/resource_bundle_accessor.o",
                          "DERIVED/../PayabliSDKPayIn-t.build/DerivedSources/resource_bundle_accessor.swift"),)),
    TreeCase("refuses a function named as a type's descriptor in the reader's vocabulary file",
             "LoggableVocabularies.o: error: refers to nominal type descriptor for PayabliSDKCore.Shadow2, which "
             "PayabliSDKPayIn/Caller.o declares",
             vocabulary=VOCABULARY_TAIL + '@_silgen_name("$s14PayabliSDKCore7Shadow2VMn")\nfunc shadow() -> Int\n\n'
             "extension CardNetwork {\n    public var shadowed: Int { shadow() }\n}\n",
             caller='@_silgen_name("$s14PayabliSDKCore7Shadow2VMn")\npublic func shadow() -> Int { 7 }\n'),
    TreeCase("refuses the sink calling another file", "UnifiedLogSink.o: error: refers to PayabliSDKCore.logCount",
             message_file="UnifiedLogSink.swift",
             message="extension UnifiedLogSink {\n    public func again() { logCount(1) }\n}\n"),
    TreeCase("refuses the sink calling the decline's file",
             "UnifiedLogSink.o: error: refers to PayabliSDKCore.PayabliErrorType.number",
             message_file="UnifiedLogSink.swift",
             message="extension UnifiedLogSink {\n    public func number() -> Int {\n"
                     "        PayabliErrorType.failed.number\n    }\n}\n"),
    TreeCase("refuses the sink calling the catalog's number",
             "UnifiedLogSink.o: error: refers to PayabliSDKCore.PayabliErrorTypeCode.rawValue",
             message_file="UnifiedLogSink.swift",
             message="extension UnifiedLogSink {\n    public func code() -> Int {\n"
                     "        PayabliErrorTypeCode.failed.rawValue\n    }\n}\n"),
    TreeCase("refuses a manifest that reads its environment", BRANCHED, source_path="Package.swift",
             source=MANIFEST_HEAD + 'let on = ProcessInfo.processInfo.environment["X"] != nil\n'
                    'let package = Package(name: "P", targets: [.target(name: "P")])\n'),
    TreeCase("refuses a manifest with a conditional block", BRANCHED, source_path="Package.swift",
             source=MANIFEST_HEAD + '#if os(Linux)\nlet x = 1\n#endif\n'
                    'let package = Package(name: "P", targets: [.target(name: "P")])\n'),
    TreeCase("refuses the plugin support module in the manifest", OTHER_SOURCE, source_path="Package.swift",
             source="import CompilerPluginSupport\n"),
    TreeCase("refuses the plugin module in the manifest", OTHER_SOURCE, source_path="Package.swift",
             source="import PackagePlugin\n"),
    TreeCase("refuses a builtin word", BUILT, source="public func f(_ n: Int) { _ = n._builtinWordValue }\n"),
    TreeCase("allows a name that ends in _value", None, source="let my_value = 1\nlet builtinCount = 2\n"),
    TreeCase("refuses compiler flags in the manifest", FLAGGED, source_path="Package.swift",
             source='swiftSettings: [.unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "X"])]\n'),
    TreeCase("refuses a module alias in a versioned manifest", FLAGGED, source_path="Package@swift-6.0.swift",
             source='.product(name: "A", package: "a", moduleAliases: ["B": "C"])\n'),
    TreeCase("refuses a demangler tree it cannot read", UNREAD_TREE, xcrun=ODD_TREE_DEMANGLER),
    TreeCase("allows a vocabulary file to call another vocabulary file", None,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n"
             "    public var logDescription: String { PayabliErrorType.failed.logDescription }\n}\n"),
    TreeCase("allows a vocabulary type to conform to another file's protocol", None,
             vocabulary="extension DeviceRoute: PayabliLoggable, Marked {\n    public var logDescription: String {\n"
             '        switch self {\n        case .idle: "idle"\n        case .waiting: "waiting"\n        }\n'
             "    }\n}\n"),
    TreeCase("refuses a logDescription that reads another file's member through a key path", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n"
             "    public var logDescription: String { read(\\.name) }\n"
             "    private func read(_ path: KeyPath<DeviceRoute, String>) -> String { self[keyPath: path] }\n}\n"),
    TreeCase("refuses a logDescription that describes another file's value by reflection", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n"
             "    public var logDescription: String { String(describing: self) }\n}\n"),
    TreeCase("refuses a logDescription that returns another file's name", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n"
             "    public var logDescription: String { name }\n}\n"),
    TreeCase("refuses a logDescription that reaches another file through a function of its own", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n"
             "    public var logDescription: String { describe(self) }\n}\n"
             "\nprivate func describe(_ phase: DeviceRoute) -> String { Namer.name(of: phase) }\n"),
    TreeCase("refuses a logDescription that takes another file's function as a value", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n    public var logDescription: String {\n"
             "        let name = Namer.name(of:)\n        return name(self)\n    }\n}\n"),
    TreeCase("refuses a member a vocabulary file does not log calling another file", BORROWED,
             vocabulary="extension DeviceRoute: PayabliLoggable {\n    public var logDescription: String {\n"
             '        switch self {\n        case .idle: "idle"\n        case .waiting: "waiting"\n        }\n'
             "    }\n}\n\nextension DeviceRoute {\n    var length: Int { Namer.name(of: self).count }\n}\n"),
    TreeCase("refuses a conformance LOGGABLE_TYPES does not list in a vocabulary file", UNPINNED,
             vocabulary='public struct Extra: PayabliLoggable {\n    public var logDescription: String { "x" }\n}\n'),
    TreeCase("refuses a route made from a string in the message's file", ROUTE_MADE,
             message='extension RouteTemplate {\n    public init(text: String) { self.init(stringLiteral: "") }\n}\n'),
    TreeCase("refuses a function that makes a route in the message's file", ROUTE_MADE,
             message='extension RouteTemplate {\n    public static func make() -> RouteTemplate { "/a" }\n}\n'),
    TreeCase("refuses a stored route in the message's file", ROUTE_MADE,
             message='extension RouteTemplate {\n    public static let root: RouteTemplate = "/"\n}\n'),
    TreeCase("refuses a free function returning an optional route in the message's file", ROUTE_MADE,
             message='public func route() -> RouteTemplate? { nil }\n'),
    TreeCase("refuses a route made in another vocabulary file", ROUTE_MADE,
             vocabulary='extension RouteTemplate {\n    public static func tap() -> RouteTemplate { "/t" }\n}\n'),
    TreeCase("refuses a response code made from text in the message's file", CODE_MADE,
             message="extension ResponseCode {\n    public init(text: String) { digits = text.count }\n}\n"),
    TreeCase("refuses a function returning an optional response code in the message's file", CODE_MADE,
             message="public func code() -> ResponseCode? { nil }\n"),
    TreeCase("refuses a transaction id made from text in a vocabulary file", ID_MADE,
             vocabulary=TRANSACTION_ID.replace(
                 "    public var", "    public init(text: String) { paypoint = text.count }\n    public var")),
    TreeCase("passes a transaction id made only by decoding in a vocabulary file", None, vocabulary=TRANSACTION_ID),
    TreeCase("refuses a property holding a route in the message's file", ROUTE_MADE,
             message='public struct Holder {\n    public var route: RouteTemplate { "/a" }\n}\n'),
    TreeCase("refuses an interpolation of text defined in the message's file",
             f"PayabliSDKCore/PayabliLogMessage.o: error: defines {STRING_SIGNATURE}", message=STRING_INTERPOLATION),
    TreeCase("refuses another file calling an interpolation of text",
             f"PayabliSDKPayIn/Caller.o: error: calls {STRING_SIGNATURE}", message=STRING_INTERPOLATION,
             caller='import PayabliSDKCore\n\npublic func f(_ s: String) -> PayabliLogMessage {\n    "v=\\(s)"\n}\n'),
    TreeCase("refuses a throwing interpolation of text defined in the message's file",
             f"PayabliLogMessage.o: error: defines {MESSAGE_INTERPOLATION}(Swift.String) throws -> ()",
             message=THROWING),
    TreeCase("refuses another file calling a throwing interpolation of text",
             f"Caller.o: error: calls {MESSAGE_INTERPOLATION}(Swift.String) throws -> ()", message=THROWING,
             caller='import PayabliSDKCore\n\npublic func f(_ s: String) throws -> PayabliLogMessage {\n'
             '    try "v=\\(s)"\n}\n'),
    TreeCase("refuses an asynchronous interpolation of text defined in the message's file",
             f"PayabliLogMessage.o: error: defines {MESSAGE_INTERPOLATION}(Swift.String) async -> ()",
             message=WAITING),
    TreeCase("refuses another file calling an asynchronous interpolation of text",
             f"(Swift.String) async -> (), an interpolation INTERPOLATIONS", message=WAITING,
             caller=CORE_IMPORT + "public func f(_ s: String) async -> PayabliLogMessage {\n"
             "    var parts = PayabliLogMessage.StringInterpolation(literalCapacity: 0, interpolationCount: 1)\n"
             "    await parts.appendInterpolation(s)\n    return PayabliLogMessage(stringInterpolation: parts)\n}\n"),
    TreeCase("refuses an interpolation of text with a result defined in the message's file",
             f"PayabliLogMessage.o: error: defines {MESSAGE_INTERPOLATION}(Swift.String) -> Swift.Bool",
             message=RETURNING),
    TreeCase("refuses another file calling an interpolation of text with a result",
             f"Caller.o: error: calls {MESSAGE_INTERPOLATION}(Swift.String) -> Swift.Bool", message=RETURNING,
             caller=TEXT_CALLER),
    TreeCase("refuses a listed interpolation's parameter with a result",
             f"Caller.o: error: calls {MESSAGE_INTERPOLATION}(Swift.Bool) -> Swift.Bool, an interpolation "
             "INTERPOLATIONS", message=FLAG_RETURNING,
             caller='import PayabliSDKCore\n\npublic func f(_ b: Bool) -> PayabliLogMessage {\n    "v=\\(b)"\n}\n'),
    TreeCase("refuses an interpolation of text in a protocol extension of the message's file",
             f"PayabliLogMessage.o: error: defines {CONSTRAINED_SIGNATURE}", message=CONSTRAINED),
    TreeCase("refuses another file calling an interpolation of text in a protocol extension",
             f"Caller.o: error: calls {CONSTRAINED_SIGNATURE}", message=CONSTRAINED, caller=TEXT_CALLER),
    TreeCase("refuses another file calling an interpolation of an unconstrained protocol extension",
             "Caller.o: error: calls (extension in PayabliSDKCore):Swift.StringInterpolationProtocol."
             "appendInterpolation(Swift.String) -> ()", message=UNCONSTRAINED, caller=TEXT_CALLER),
    TreeCase("refuses another file calling a literal initializer of text", "Caller.o: error: calls "
             "PayabliSDKCore.PayabliLogMessage.init(stringLiteral: Swift.String) -> PayabliSDKCore.PayabliLogMessage. "
             "Build", message="extension PayabliLogMessage {\n"
             "    public init(stringLiteral text: String) { self.init(unchecked: text) }\n}\n",
             caller=CORE_IMPORT + "public func f(_ s: String) -> PayabliLogMessage {\n"
             "    PayabliLogMessage(stringLiteral: s)\n}\n"),
    TreeCase("refuses a code rewritten in place in the message's file",
             "defines PayabliSDKCore.reread(_: inout PayabliSDKCore.ResponseCode, text: Swift.String) -> (). "
             + CODE_MADE,
             message="public func reread(_ code: inout ResponseCode, text: String) { _ = (code, text) }\n"),
    TreeCase("refuses a code that rewrites itself in the message's file",
             f"defines PayabliSDKCore.ResponseCode.read(Swift.String) -> (). {CODE_MADE}",
             message="extension ResponseCode {\n    public mutating func read(_ text: String) { _ = text }\n}\n"),
    TreeCase("refuses an opaque result in the message's file",
             f"defines PayabliSDKCore.anyRoute() -> some. {HIDDEN}",
             message='package func anyRoute() -> some PayabliLoggable { "/a" as RouteTemplate }\n'),
    TreeCase("refuses a second stored code in the message's file",
             f"defines PayabliSDKCore.Held.otherCode.getter : PayabliSDKCore.ResponseCode?. {CODE_MADE}",
             message="public struct Held {\n    public let otherCode: ResponseCode?\n}\n"),
    TreeCase("refuses a type declared inside a function that names a route in the message's file",
             "defines init() -> Local #1 in PayabliSDKCore.routeLocal() -> PayabliSDKCore.RouteTemplate? in Local #1",
             message="public func routeLocal() -> RouteTemplate? {\n    struct Local {}\n    _ = Local()\n"
             "    return nil\n}\n"),
    TreeCase("refuses a response made in the message's file", "A response is made only by the transport",
             message="extension PayabliResponse {\n    public static func empty() -> PayabliResponse {\n"
             "        .withoutBody(statusCode: 200)\n    }\n}\n"),
    TreeCase("refuses another file calling a new response factory",
             "Caller.o: error: calls static PayabliSDKCore.PayabliResponse.declined(code: Swift.Int) -> "
             "PayabliSDKCore.PayabliResponse, a member of PayabliSDKCore.PayabliResponse that TYPE_RULES",
             message_file="PayabliResponse.swift",
             message="extension PayabliResponse {\n    public static func declined(code: Int) -> PayabliResponse {\n"
             "        PayabliResponse(statusCode: code, headers: [:], body: Data([7]))\n    }\n}\n",
             caller=CORE_IMPORT + "public func f() -> PayabliResponse { .declined(code: 402) }\n"),
    TreeCase("refuses the pay-in error building a response with a body",
             "PayabliSDKPayIn/PayabliPayInError.o: error: calls PayabliSDKCore.PayabliResponse.init(",
             caller_file="PayabliPayInError",
             caller="import Foundation\n" + CORE_IMPORT + "public func f() -> PayabliResponse {\n"
             "    PayabliResponse(statusCode: 1, headers: [:], body: Data([7]))\n}\n"),
    TreeCase("allows closures, a local function, a list, a forwarder and a default argument over the stored code",
             None, message_file="PayabliError.swift", message=OVER_HELD_CODE),
    TreeCase("refuses an extension of text that makes a record in the message's file",
             "PayabliLogMessage.o: error: defines (extension in PayabliSDKCore):Swift.String.logged.getter : "
             f"PayabliSDKCore.PayabliLogMessage. {RECORD_MADE}", message=LOGGED_TEXT),
    TreeCase("refuses another file calling an extension of text that makes a record",
             "Caller.o: error: calls (extension in PayabliSDKCore):Swift.String.logged.getter : "
             f"PayabliSDKCore.PayabliLogMessage, {AROUND_RECORD}", message=LOGGED_TEXT,
             caller=CORE_IMPORT + "public func f(_ s: String) -> PayabliLogMessage { s.logged }\n"),
    TreeCase("refuses a free function that makes a record in the message's file",
             f"defines PayabliSDKCore.verbatim(Swift.String) -> PayabliSDKCore.PayabliLogMessage. {RECORD_MADE}",
             message=VERBATIM),
    TreeCase("refuses another file calling a free function that makes a record",
             f"Caller.o: error: calls PayabliSDKCore.verbatim(Swift.String) -> PayabliSDKCore.PayabliLogMessage, "
             f"{AROUND_RECORD}", message=VERBATIM,
             caller=CORE_IMPORT + "public func f(_ s: String) -> PayabliLogMessage { verbatim(s) }\n"),
    TreeCase("refuses text stored on a closed enum in the message's file",
             f"defines static PayabliSDKCore.ErrorDomain.lastText : Swift.String. {SHARED}",
             message="extension ErrorDomain {\n    public static var lastText = \"\"\n}\n"),
    TreeCase("refuses text stored on a closed enum in the reader's vocabulary file",
             f"defines static PayabliSDKTapToPay.CardNetwork.lastText.setter : Swift.String. {SHARED}",
             vocabulary=BASE["PayabliSDKTapToPay"]["LoggableVocabularies.swift"].removeprefix(
                 "\nimport PayabliSDKCore\n")
             + "extension CardNetwork {\n    public static var lastText = \"\"\n}\n"),
    TreeCase("refuses a stored error that carries text on a closed enum in the message's file",
             "defines static PayabliSDKCore.ErrorDomain.lastDecline : PayabliSDKCore.PayabliDeclineError?. "
             + SHARED, message="extension ErrorDomain {\n    public static var lastDecline: PayabliDeclineError?\n}\n"),
    TreeCase("refuses a global variable in the message's file",
             f"defines PayabliSDKCore.lastText : Swift.String. {SHARED}", message="public var lastText = \"\"\n"),
    TreeCase("refuses a global variable's addressor in the message's file",
             f"defines PayabliSDKCore.lastText.unsafeMutableAddressor : Swift.String. {SHARED}",
             message="public var lastText = \"\"\n"),
    TreeCase("refuses a static constant's initialization in the message's file",
             f"defines one-time initialization function for fixedText. {SHARED}",
             message="extension ErrorDomain {\n    static let fixedText = \"x\"\n}\n"),
    TreeCase("refuses a generic parameter that hands a value back in the message's file",
             f"defines PayabliSDKCore.hand<A>(_: Swift.String, to: (A) -> ()) -> (). {HIDDEN}", message=GENERIC_HAND),
    TreeCase("refuses an existential parameter that hands a value back in the message's file",
             f"defines PayabliSDKCore.hand(_: Swift.String, to: (Any) -> ()) -> (). {HIDDEN}", message=ANY_HAND),
    TreeCase("refuses a closure whose own type names no code inside a function that names one",
             "defines closure #1 (Swift.Int) -> Swift.Bool in static "
             "PayabliSDKCore.ResponseCode.anyOf([PayabliSDKCore.ResponseCode]) -> Swift.Bool. A response code",
             message="extension ResponseCode {\n    public static func anyOf(_ codes: [ResponseCode]) -> Bool {\n"
             "        let found = [1].contains { _ in true }\n        return found && !codes.isEmpty\n    }\n}\n"),
    TreeCase("refuses a stored property's initial value that names a route in the message's file",
             "defines variable initialization expression of PayabliSDKCore.Holder.route : "
             "PayabliSDKCore.RouteTemplate?. A route",
             message="public struct Holder {\n    public var route: RouteTemplate? = nil\n}\n"),
    *(TreeCase(f"refuses the message calling {label} the decline's file defines",
               f"PayabliSDKCore/PayabliLogMessage.o: error: refers to {symbol}, which PayabliSDKCore/PayabliError.o",
               message_file="PayabliError.swift", message=shadow, message_objects=("PayabliLogMessage.o",))
      for label, symbol, shadow in (
          ("a digit's numeric type", "(extension in PayabliSDKCore):Swift.Unicode.Scalar.Properties.numericType.getter"
           " : Swift.Unicode.NumericType?",
           "extension Unicode.Scalar.Properties {\n    var numericType: Unicode.NumericType? { nil }\n}\n"),
          ("a maximum", "PayabliSDKCore.max(Swift.Int, Swift.Int) -> Swift.Int",
           "func max(_ a: Int, _ b: Int) -> Int { 0 }\n"),
          ("a number's text", "(extension in PayabliSDKCore):Swift.String.init(Swift.Int) -> Swift.String",
           "extension String {\n    init(_ value: Int) { self = \"\" }\n}\n"),
      )),
    TreeCase("refuses a closure making a record inside a listed declaration in the decline's file",
             f"defines closure #1 (Swift.Int) -> PayabliSDKCore.PayabliLogMessage in "
             f"PayabliSDKCore.PayabliDeclineError.carrying(httpStatus: Swift.Int?, rawCode: Swift.String?, "
             f"loggedCode: PayabliSDKCore.ResponseCode?) -> PayabliSDKCore.PayabliDeclineError. {CLOSURE_RECORD}",
             message_file="PayabliError.swift",
             message=CARRYING.replace("{CLOSURE}", '{ (n: Int) -> PayabliLogMessage in "\\(n)" }')),
    TreeCase("refuses a closure taking Any inside a listed declaration in the decline's file",
             f"defines closure #1 (Any) -> Swift.Int in PayabliSDKCore.PayabliDeclineError.carrying(httpStatus: "
             f"Swift.Int?, rawCode: Swift.String?, loggedCode: PayabliSDKCore.ResponseCode?) -> "
             f"PayabliSDKCore.PayabliDeclineError. {CLOSURE_HIDDEN}", message_file="PayabliError.swift",
             message=CARRYING.replace("{CLOSURE}", "{ (_: Any) in 1 }")),
    TreeCase("refuses a closure making a record inside an unlisted member in the reader's vocabulary file",
             f"defines closure #1 (Swift.Int) -> PayabliSDKCore.PayabliLogMessage in "
             f"PayabliSDKTapToPay.CardNetwork.count.getter : Swift.Int. {CLOSURE_RECORD}",
             vocabulary=BASE["PayabliSDKTapToPay"]["LoggableVocabularies.swift"].removeprefix(
                 "\nimport PayabliSDKCore\n")
             + 'extension CardNetwork {\n    public var count: Int {\n'
             '        let made = { (n: Int) -> PayabliLogMessage in "\\(n)" }\n        _ = made\n        return 1\n'
             '    }\n}\n'),
    TreeCase("refuses a merged copy of an existential result in the reader's vocabulary file",
             f"defines merged static PayabliSDKTapToPay.CardNetwork.probe() -> Any. {HIDDEN}",
             vocabulary=VOCABULARY_TAIL + ANY_PROBE, xcrun=marking_nm("5probeypyFZ", "Tm")),
    TreeCase("refuses an existential result's async function pointer in the reader's vocabulary file",
             f"defines async function pointer to static PayabliSDKTapToPay.CardNetwork.later() async -> Any. {HIDDEN}",
             vocabulary=VOCABULARY_TAIL + "extension CardNetwork {\n"
             "    public static func later() async -> Any {\n        await Task.yield()\n        return 1\n    }\n}\n"),
    TreeCase("refuses an existential result's partial function in the reader's vocabulary file",
             "defines (1) suspend resume partial function for static PayabliSDKTapToPay.CardNetwork.later() async "
             f"-> Any. {HIDDEN}",
             vocabulary=VOCABULARY_TAIL + "extension CardNetwork {\n"
             "    public static func later() async -> Any {\n        await Task.yield()\n        return 1\n    }\n}\n"),
    TreeCase("refuses an existential result's @objc thunk in the reader's vocabulary file",
             f"defines @objc PayabliSDKTapToPay.Holder.value() -> Any. {HIDDEN}",
             vocabulary="import Foundation\n" + VOCABULARY_TAIL
             + "public final class Holder: NSObject {\n    @objc public func value() -> Any { 1 }\n}\n"),
    TreeCase("allows a back deployment thunk of a standard library generic in the reader's vocabulary file", None,
             xcrun=adding_nm("LoggableVocabularies", "_$sSN8containsySbxFTwb")),
    *(TreeCase(f"allows the form {text.strip()} of every listed interpolation", None,
               xcrun=marking_nm(INTERPOLATION_SYMBOL, suffix)) for suffix, text in MARKERS),
    TreeCase("allows a computed static number in the message's file", None,
             message="extension ErrorDomain {\n    public static var count: Int { 2 }\n}\n"),
    TreeCase("refuses an existential loggable result in the message's file",
             f"defines PayabliSDKCore.anyValue() -> PayabliSDKCore.PayabliLoggable. {HIDDEN}",
             message="package func anyValue() -> any PayabliLoggable { ErrorDomain.other }\n"),
    TreeCase("refuses an Any result in the message's file", f"defines PayabliSDKCore.anything() -> Any. {HIDDEN}",
             message='public func anything() -> Any { "/a" as RouteTemplate }\n'),
    TreeCase("refuses the charge building a field presence through an initializer that takes text",
             "PayabliSDKTapToPay/PayabliTTP+Charge.o: error: calls PayabliSDKTapToPay.CustomerFieldPresence.init("
             "field: PayabliSDKTapToPay.LoggedCustomerField, isSet: Swift.Bool, text: Swift.String?)",
             caller=TAP_IMPORT + "public func f() -> CustomerFieldPresence {\n"
             "    CustomerFieldPresence(field: .email, isSet: true, text: nil)\n}\n",
             caller_file="PayabliTTP+Charge", caller_target="PayabliSDKTapToPay"),
    TreeCase("refuses a mirror of its own on a loggable type in the reader's vocabulary file",
             f"defines protocol conformance descriptor for PayabliSDKTapToPay.CustomerFieldPresence : "
             f"Swift.CustomReflectable in PayabliSDKTapToPay. {OWN_MIRROR}",
             vocabulary=BASE["PayabliSDKTapToPay"]["LoggableVocabularies.swift"].removeprefix(
                 "\nimport PayabliSDKCore\n")
             + "extension CustomerFieldPresence: CustomReflectable {\n"
             "    public var customMirror: Mirror { Mirror(self, children: [:]) }\n}\n"),
    TreeCase("refuses a sink that calls no unified-log function", "calls no unified-log function", sink_object="quiet"),
    TreeCase("refuses a release sink that writes a value in the clear", "which a release build must write private",
             sink_object="clear"),
    TreeCase("allows a sink that writes in the clear in a Debug build only", None, sink_object="clear-in-debug"),
    TreeCase("refuses a release sink whose formats cannot be read", "holds no unified-log format",
             sink_object="formatless"),
    TreeCase("refuses a sink that calls NSLog", "PayabliSDKCore/UnifiedLogSink.o: error: calls Foundation.NSLog",
             sink_object="nslog"),
]


def compile_swift(module: str, sources: dict[str, str], folder: Path, modules: Path, *,
                  emit_module: bool = False, flags: tuple[str, ...] = ()) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    for name, text in sources.items():
        (folder / name).write_text(text, encoding="utf-8")
    command = [*SWIFTC, *flags, "-module-name", module, "-I", str(modules), "-c", *sources]
    if emit_module:
        command += ["-emit-module", "-emit-module-path", str(modules / f"{module}.swiftmodule")]
    run = subprocess.run(command, cwd=folder, capture_output=True, text=True, check=False, timeout=600)
    if run.returncode:
        raise SystemExit(f"error: {module} {', '.join(sources)} did not compile\n{run.stderr}")


def compile_c(name: str, text: str, folder: Path) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    (folder / f"{name}.c").write_text(text, encoding="utf-8")
    run = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "clang", "-target", "arm64-apple-ios18.0-simulator",
                          "-c", f"{name}.c", "-o", f"{name}.o"], cwd=folder, capture_output=True, text=True,
                         check=False, timeout=300)
    if run.returncode:
        raise SystemExit(f"error: {name}.c did not compile\n{run.stderr}")


def folder_of(case: Case) -> str:
    return case.folder or f"{case.target}-t.build"


def object_of(index: int, case: Case) -> str:
    return case.file or f"Probe{index:02}.o"


def build_objects(work: Path) -> dict[str, Path]:
    """Compile the base targets and every probe once.

    - Parameter work: an empty folder.
    - Returns: each compiled object by its key: `<target>/<file>` for the base, `probe<n>` and `sink-<kind>` otherwise.
    """
    modules = work / "modules"
    modules.mkdir()
    compile_swift("PayabliSDKCore", CORE, work / "src" / "PayabliSDKCore", modules, emit_module=True)
    compile_swift("PayabliSDKTapToPay", BASE["PayabliSDKTapToPay"], work / "src" / "PayabliSDKTapToPay", modules,
                  emit_module=True)
    jobs = [lambda target=target, sources=sources: compile_swift(target, sources, work / "src" / target, modules)
            for target, sources in BASE.items() if target != "PayabliSDKTapToPay"]
    for index, case in enumerate(CASES):
        folder = work / "src" / f"probe{index:02}"
        if case.language == "c":
            jobs.append(lambda folder=folder, case=case, index=index:
                        compile_c(f"Probe{index:02}", case.source, folder))
        else:
            module = case.target if not case.folder else "Probe"
            jobs.append(lambda folder=folder, case=case, index=index, module=module:
                        compile_swift(module, {f"Probe{index:02}.swift": case.source}, folder, modules,
                                      flags=NO_STUBS if case.language == "swift-no-stubs" else ()))
    for index, case in enumerate(TREE_CASES):
        if case.vocabulary is not None:
            sources = {"LoggableVocabularies.swift": "import PayabliSDKCore\n\n" + case.vocabulary,
                       "Names.swift": NAMES}
            jobs.append(lambda folder=work / "src" / f"vocabulary{index:02}", sources=sources:
                        compile_swift("PayabliSDKTapToPay", sources, folder, modules))
    for index, case in enumerate(TREE_CASES):
        if case.message is not None and case.caller is None:
            sources = CORE | {case.message_file: CORE[case.message_file] + case.message}
            jobs.append(lambda folder=work / "src" / f"message{index:02}", sources=sources:
                        compile_swift("PayabliSDKCore", sources, folder, modules))
        elif case.caller is not None and case.message is None:
            # A caller in a target whose module the base built is its own module, placed in that target's folder.
            jobs.append(lambda folder=work / "src" / f"caller{index:02}", case=case:
                        compile_swift("PayabliSDKPayIn" if case.caller_target == "PayabliSDKPayIn" else "Probe",
                                      {f"{case.caller_file}.swift": case.caller}, folder, modules))
        elif case.message is not None:
            own = work / f"modules-message{index:02}"
            shutil.copytree(modules, own)
            sources = CORE | {case.message_file: CORE[case.message_file] + case.message}

            def message_and_caller(index: int = index, own: Path = own, sources: dict[str, str] = sources,
                                   caller: str = case.caller) -> None:
                compile_swift("PayabliSDKCore", sources, work / "src" / f"message{index:02}", own, emit_module=True)
                compile_swift("PayabliSDKPayIn", {f"{TREE_CASES[index].caller_file}.swift": caller},
                              work / "src" / f"caller{index:02}", own)
            jobs.append(message_and_caller)
    sinks = {"quiet": QUIET_SINK, "nslog": NSLOG_SINK, "clear": CLEAR_SINK, "formatless": FORMATLESS_SINK}
    for kind, text in sinks.items():
        jobs.append(lambda kind=kind, text=text: compile_swift("PayabliSDKCore", {"UnifiedLogSink.swift": text},
                                                               work / "src" / f"sink-{kind}", modules))
    with ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(lambda job: job(), jobs))
    objects = {f"PayabliSDKCore/{name[:-6]}.o": work / "src" / "PayabliSDKCore" / f"{name[:-6]}.o" for name in CORE}
    for target, sources in BASE.items():
        objects |= {f"{target}/{name[:-6]}.o": work / "src" / target / f"{name[:-6]}.o" for name in sources}
    objects |= {f"probe{index:02}": work / "src" / f"probe{index:02}" / f"Probe{index:02}.o"
                for index in range(len(CASES))}
    objects |= {f"sink-{kind}": work / "src" / f"sink-{kind}" / "UnifiedLogSink.o"
                for kind in ("quiet", "nslog", "clear", "formatless")}
    objects |= {f"message{index:02}": work / "src" / f"message{index:02}" / f"{case.message_file[:-6]}.o"
                for index, case in enumerate(TREE_CASES) if case.message is not None}
    objects |= {f"caller{index:02}": work / "src" / f"caller{index:02}" / f"{case.caller_file}.o"
                for index, case in enumerate(TREE_CASES) if case.caller is not None}
    objects |= {f"vocabulary{index:02}-{name}": work / "src" / f"vocabulary{index:02}" / name
                for index, case in enumerate(TREE_CASES) if case.vocabulary is not None
                for name in ("LoggableVocabularies.o", "Names.o")}
    return objects


def lay_out(derived: Path, placed: list[tuple[str, str, str, Path]],
            configurations: tuple[str, ...] = CONFIGURATIONS, only: dict[str, tuple[str, ...]] | None = None) -> None:
    """Link each object into the Debug layout of each configuration.

    - Parameter derived: the derived data folder to fill.
    - Parameter placed: each object's target folder, architecture, file name and compiled path.
    - Parameter configurations: the configurations to fill.
    - Parameter only: for an object's compiled path, the configurations it alone goes in.
    """
    for folder, arch, name, source in placed:
        for configuration in (only or {}).get(str(source), configurations):
            target = derived / INTERMEDIATES / configuration / folder / "Objects-normal" / arch / name
            target.parent.mkdir(parents=True, exist_ok=True)
            os.symlink(source, target)


def write_maps(derived: Path, root: Path, placed: list[tuple[str, str, str, Path]],
               configurations: tuple[str, ...] = CONFIGURATIONS, only: dict[str, tuple[str, ...]] | None = None,
               case: TreeCase | None = None) -> None:
    """Write each objects folder's output file map, naming a source under the root for every object placed there, and
    an empty file at each such source the root does not hold.

    - Parameter derived: the derived data folder `lay_out` filled.
    - Parameter root: the repository root.
    - Parameter placed: what `lay_out` placed.
    - Parameter configurations: the configurations it filled.
    - Parameter only: for an object's compiled path, the configurations it alone went in.
    - Parameter case: the tree case whose sources, files, links and missing map apply.
    """
    for path, text in case.files if case else ():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(text, encoding="utf-8")
    for path, target in case.links if case else ():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        os.symlink(target, root / path)
    named = dict(case.sources_of) if case else {}
    pinned = {"PayabliSDKCore/UnifiedLogSink.o": SINK_SOURCE, "PayabliSDKCore/PayabliLogMessage.o": MESSAGE_SOURCE}
    folders: dict[Path, list[str]] = {}
    for folder, arch, name, compiled in placed:
        for configuration in (only or {}).get(str(compiled), configurations):
            objects = derived / INTERMEDIATES / configuration / folder / "Objects-normal" / arch
            folders.setdefault(objects, []).append(name)
    for objects, names in folders.items():
        target = target_name(objects.parents[1].name)
        names += [key.split("/")[1] for key in named if key.split("/")[0] == target and key.split("/")[1] not in names]
        entries: dict[str, dict[str, str]] = {"": {"swift-dependencies": str(objects / "module.swiftdeps")}}
        for name in names:
            key = f"{target}/{name}"
            spelled = named.get(key) or pinned.get(key) or f"Sources/{target}/{name[:-2]}.swift"
            if spelled.startswith("DERIVED/"):
                source = f"{objects.parents[1]}/{spelled.removeprefix('DERIVED/')}"
            else:
                source = f"{root}/{spelled}"
                if key not in named and key not in pinned and not (root / spelled).exists():
                    (root / spelled).parent.mkdir(parents=True, exist_ok=True)
                    (root / spelled).write_text("\n", encoding="utf-8")
            entries[source] = {"object": str(objects / name)}
        if not case or case.no_map != objects.parents[1].name:
            (objects / f"{target}-OutputFileMap.json").write_text(json.dumps(entries), encoding="utf-8")


def base_objects(objects: dict[str, Path], case: TreeCase | None = None) -> list[tuple[str, str, str, Path]]:
    placed = []
    for key, path in objects.items():
        if "/" not in key:
            continue
        target, name = key.split("/")
        if case and (target == case.omit or (key == "PayabliSDKCore/UnifiedLogSink.o" and case.sink_object != "base")
                     or (key == "PayabliSDKTapToPay/LoggableVocabularies.o" and case.vocabulary is not None)
                     or (case.message is not None and key == f"PayabliSDKCore/{case.message_file[:-6]}.o")
                     or key.removeprefix("PayabliSDKCore/") in case.message_objects or key in case.drop):
            continue
        placed.append((f"{target}-t.build", "arm64", name, path))
    if case and case.vocabulary is not None:
        index = TREE_CASES.index(case)
        placed += [("PayabliSDKTapToPay-t.build", "arm64", name, objects[f"vocabulary{index:02}-{name}"])
                   for name in ("LoggableVocabularies.o", "Names.o")]
    if case and case.message is not None:
        built = objects[f"message{TREE_CASES.index(case):02}"]
        placed += [("PayabliSDKCore-t.build", "arm64", name, built.parent / name)
                   for name in (f"{case.message_file[:-6]}.o", *case.message_objects)]
    if case and case.caller is not None:
        placed.append((f"{case.caller_target}-t.build", "arm64", f"{case.caller_file}.o",
                       objects[f"caller{TREE_CASES.index(case):02}"]))
    if case and case.sink_object in ("quiet", "nslog", "clear", "formatless"):
        placed.append(("PayabliSDKCore-t.build", "arm64", "UnifiedLogSink.o", objects[f"sink-{case.sink_object}"]))
    if case and case.sink_object == "clear-in-debug":
        placed += [("PayabliSDKCore-t.build", "arm64", "UnifiedLogSink.o", objects["sink-clear"]),
                   ("PayabliSDKCore-t.build", "arm64", "UnifiedLogSink.o", objects["PayabliSDKCore/UnifiedLogSink.o"])]
    return placed


def fixture_root(root: Path, sink: bool = True) -> Path:
    """Fill a repository root with the real sink and the real allowed list, plus FIXTURE_ALLOWED.

    - Parameter root: the folder to fill.
    - Parameter sink: whether to copy the sink's source.
    - Returns: the root.
    """
    if sink:
        (root / SINK_SOURCE).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(REPO / SINK_SOURCE, root / SINK_SOURCE)
        shutil.copyfile(REPO / MESSAGE_SOURCE, root / MESSAGE_SOURCE)
    (root / ALLOWED_FILE).parent.mkdir(parents=True, exist_ok=True)
    text = (REPO / ALLOWED_FILE).read_text(encoding="utf-8")
    (root / ALLOWED_FILE).write_text(text + "".join(f"{symbol}\n" for symbol in FIXTURE_ALLOWED), encoding="utf-8")
    return root


MANIFEST_CACHE = Path(tempfile.mkdtemp(prefix="manifests-"))


def run_check(check: Path, derived: Path, root: Path, env: dict[str, str] | None = None) -> tuple[int, str]:
    try:
        # SwiftPM takes seconds to read a manifest, and every mutation reruns each tree case.
        # A broken check gets its own copy, so one that caches a manifest it could not read breaks no other run.
        cache = MANIFEST_CACHE
        if check != CHECK:
            cache = check.parent / "manifests"
            if not cache.exists():
                shutil.copytree(MANIFEST_CACHE, cache)
        env = {**(env or os.environ), "CHECK_LOG_SYMBOLS_MANIFEST_CACHE": str(cache)}
        run = subprocess.run([sys.executable, str(check), str(derived), str(root)], capture_output=True, text=True,
                             check=False, timeout=300, env=env)
    except subprocess.TimeoutExpired:
        return -1, "the check ran past 300 seconds"
    output = run.stdout + run.stderr
    if run.returncode not in (0, 1):
        # The check answers 0 or 1; anything else is a kill or an abort, which refused nothing.
        output += f"\nthe check exited with status {run.returncode}"
    return run.returncode, output


def target_name(folder: str) -> str:
    return re.sub(r"(-[a-z])?\.build$", "", folder)


def run_cases(check: Path, objects: dict[str, Path], work: Path,
              baseline: dict[str, bool] | None = None) -> list[tuple[str, bool, str]]:
    """Run the check on one tree holding every probe, then on each tree case.

    - Parameter check: the check script to run.
    - Parameter objects: what `build_objects` compiled.
    - Parameter work: a folder for the trees.
    - Parameter baseline: each case's verdict on the unbroken check; given, the run stops at the first case whose
      verdict differs from it.
    - Returns: each case's label, whether its verdict was the expected one, and the output behind it.
    """
    tree = Path(tempfile.mkdtemp(dir=work))
    probes = [(folder_of(case), case.arch, object_of(index, case), objects[f"probe{index:02}"])
              for index, case in enumerate(CASES)]
    only = {str(objects[f"probe{index:02}"]): case.configurations for index, case in enumerate(CASES)}
    lay_out(tree, base_objects(objects) + probes, only=only)
    write_maps(tree, fixture_root(tree / "root"), base_objects(objects) + probes, only=only)
    _, output = run_check(check, tree, tree / "root")
    lines = output.splitlines()
    results = []
    for index, case in enumerate(CASES):
        prefix = f"{target_name(folder_of(case))}/{object_of(index, case)}: error:"
        own = [line for line in lines if line.startswith(prefix)]
        ok = any(case.refused in line for line in own) if case.refused else not own
        # A crash is shown to every case, so one with refusals of its own cannot hide it.
        results.append((case.label, ok, output if CRASHED.search(output) else "\n".join(own) or output))
    if baseline and any(ok != baseline[label] for label, ok, _ in results):
        return results

    for case in TREE_CASES:
        tree = Path(tempfile.mkdtemp(dir=work))
        # Only one case puts the sink that writes in the clear in a Debug build alone.
        debug_only = {str(objects["sink-clear"]): ("Debug-iphonesimulator",),
                      str(objects["PayabliSDKCore/UnifiedLogSink.o"]): ("Release-iphoneos", "Release-iphonesimulator")}
        lay_out(tree / "derived", base_objects(objects, case), case.configurations,
                only=debug_only if case.sink_object == "clear-in-debug" else None)
        for configuration in case.configurations if case.garbage else ():
            garbage = tree / "derived" / INTERMEDIATES / configuration / "PayabliSDKPayIn-t.build/Objects-normal/arm64"
            (garbage / "Garbage.o").write_text("not an object\n", encoding="utf-8")
        root = tree / "root"
        sink = root / SINK_SOURCE
        sink.parent.mkdir(parents=True)
        if case.sink_text == "real":
            shutil.copyfile(REPO / SINK_SOURCE, sink)
        elif case.sink_text is not None:
            sink.write_text(case.sink_text, encoding="utf-8")
        message = (REPO / MESSAGE_SOURCE).read_bytes()
        if case.message_text == "edited":
            # The first line's last byte, flipped: the import's name changes and no rule reads it, so only the pin can.
            index = message.index(b"\n") - 1
            (root / MESSAGE_SOURCE).write_bytes(message[:index] + bytes([message[index] ^ 0x01]) + message[index + 1:])
        elif case.message_text is not None:
            (root / MESSAGE_SOURCE).write_bytes(message)
        if case.allowed_file:
            fixture_root(root, sink=False)
        if case.source is not None:
            (root / case.source_path).parent.mkdir(parents=True, exist_ok=True)
            (root / case.source_path).write_text(case.source, encoding="utf-8")
        write_maps(tree / "derived", root, base_objects(objects, case), case.configurations, case=case)
        env = None
        if case.xcrun:
            (tree / "bin").mkdir()
            (tree / "bin" / "xcrun").write_text(case.xcrun, encoding="utf-8")
            (tree / "bin" / "xcrun").chmod(0o755)
            env = {**os.environ, "PATH": f"{tree / 'bin'}:{os.environ['PATH']}"}
        status, output = run_check(check, tree / "derived", root, env)
        ok = (status == 1 and case.refused in output) if case.refused else (status == 0 and not output.strip())
        results.append((case.label, ok, output))
        if baseline and ok != baseline[case.label]:
            return results
    return results


# Each mutation breaks one guarantee of the check: (the guarantee, the text, its replacement).
MUTATIONS = [
    ("an unlisted interpolation call is refused",
     '        return f"calls {demangled}, an interpolation INTERPOLATIONS in this check does not list"',
     "        pass"),
    ("a vocabulary file's definitions are read against its list",
     "and (reason := unlisted_definition(demangled, context.trees[raw]))]", "and (reason := None)]"),
    ("an interpolation's effects and result are read", "and demangled not in LISTED_INTERPOLATIONS)",
     'and re.sub(r"\\)(?: async)?(?: throws)? -> .*$", ") -> ()", demangled) not in LISTED_INTERPOLATIONS)'),
    ("an interpolation of the protocol is the message's",
     '\n                                   r"|Swift\\.StringInterpolationProtocol)\\b")', '")\\b")'),
    ("an interpolation of the message is read in any form", 'r"(?<![\\w.])(?:PayabliSDKCore\\.PayabliLogMessage"',
     'r"^(?:PayabliSDKCore\\.PayabliLogMessage"'),
    ("a type rule's callers are read", "if callers is EVERY or name in callers:", "if True:"),
    ("an unlisted member is refused",
     '            return f"calls {demangled}, a member of {type_name} that TYPE_RULES in this check does not list"',
     "            pass"),
    ("a static member is a member", 'rf"(?:static )?{re.escape(type_name)}', 'rf"{re.escape(type_name)}'),
    ("a route's path is listed", '(r"path\\.getter : Swift\\.String", EVERY)',
     '(r"path\\.getter : Swift\\.String", frozenset())'),
    ("an error's domain is read by the listed files only",
     'frozenset({TAP + "ErrorSummary.o", TAP + "AppAttestService+Requests.o",\n'
     '                                               CORE + "PayabliService.o"})', "EVERY"),
    ("a card network is parsed by the reader only",
     'frozenset({TAP + "FiservCardReader.o"})), (r".*", EVERY)),\n    "PayabliSDKTapToPay.ReaderTransactionState"',
     'EVERY), (r".*", EVERY)),\n    "PayabliSDKTapToPay.ReaderTransactionState"'),
    ("a reader state is parsed by the reader only", '"PayabliSDKTapToPay.ReaderTransactionState": (', '"Nothing": ('),
    ("a field presence is built by the charge only", '"PayabliSDKTapToPay.CustomerFieldPresence": (', '"Nothing": ('),
    ("a field presence's initializer is listed whole",
     'r"init\\(field: PayabliSDKTapToPay\\.LoggedCustomerField, isSet: Swift\\.Bool\\) -> "\n'
     '         r"PayabliSDKTapToPay\\.CustomerFieldPresence"', 'r"init\\(field: .*"'),
    ("a loggable type's own mirror is refused", "        if mirror and mirror[\"type\"] in LOGGABLE_TYPES:",
     "        if False:"),
    ("only a loggable type's own mirror is refused", '        if mirror and mirror["type"] in LOGGABLE_TYPES:',
     "        if mirror:"),
    ("a response is built by the transport only", '"PayabliSDKCore.PayabliResponse": (\n', '"Nothing": (\n'),
    ("a response with a body is built by the transport only",
     'r"PayabliSDKCore\\.PayabliResponse", frozenset({CORE + "PayabliService.o"})),',
     'r"PayabliSDKCore\\.PayabliResponse", EVERY),'),
    ("a response without a body is built by the pay-in error only",
     'frozenset({"PayabliSDKPayIn/PayabliPayInError.o"})),\n        (r"(?:statusCode',
     'EVERY),\n        (r"(?:statusCode'),
    ("a response's other members are each listed",
     '(r"header\\(Swift\\.String\\) -> Swift\\.String\\?", EVERY)),',
     '(r"header\\(Swift\\.String\\) -> Swift\\.String\\?", EVERY), (r".*", EVERY)),'),
    ("a code's members are listed", '"PayabliSDKCore.ResponseCode": (),', ""),
    ("a code is decoded by the listed files only",
     '"PayabliSDKCore.ResponseCode": frozenset({CORE + "PayabliService.o", CORE + "ResponseEnvelope.o"}),', ""),
    ("the envelope is decoded by the listed files only",
     '"PayabliSDKCore.PayabliV2Envelope": frozenset({CORE + "PayabliV2Decoding.o", TAP + "TTPTransactionClient.o"}),',
     ""),
    ("a decline is decoded by the listed files only",
     '"PayabliSDKCore.PayabliDeclineError": frozenset({CORE + "PayabliService.o"}),', ""),
    ("a transaction id is decoded by the listed files only",
     '"PayabliSDKTapToPay.TransactionId": frozenset({TAP + "TTPTransactionWireFormat.o"}),', ""),
    ("the opening's answer is decoded by the listed files only",
     '"PayabliSDKTapToPay.InitiateData": frozenset({TAP + "TTPTransactionClient.o"}),', ""),
    ("a decoder is found by its conformance", r'r"(?: : Swift\.Decodable\b|\.init', r'r"(?:\.init'),
    ("a generic type's decoder is found", '{re.escape(name)}(?:<[^>]*>)?"', '{re.escape(name)}"'),
    ("a conformance LOGGABLE_TYPES does not list is refused", 'conformance["type"] not in LOGGABLE_TYPES', "False"),
    ("a listed conformance is allowed", '"PayabliSDKTapToPay.CardNetwork", "PayabliSDKTapToPay.DeviceRoute",',
     '"PayabliSDKTapToPay.DeviceRoute",'),
    ("each type's own initializer is allowed", "| MADE_BY |", "|"),
    ("a stored code's accessors are allowed", "| HELD |", "|"),
    ("the vocabulary's other symbols are allowed", "| HELD | DEFINED", "| HELD"),
    ("a route's maker is listed",
     '    "PayabliSDKCore.RouteTemplate.init(stringLiteral: Swift.StaticString) -> PayabliSDKCore.RouteTemplate",\n',
     ""),
    ("a response code's maker is listed",
     '    "PayabliSDKCore.ResponseCode.init(from: Swift.Decoder) throws -> PayabliSDKCore.ResponseCode",\n', ""),
    ("a transaction id's maker is listed",
     '    "PayabliSDKTapToPay.TransactionId.init(from: Swift.Decoder) throws -> PayabliSDKTapToPay.TransactionId",\n',
     ""),
    ("a route is pinned", '    "PayabliSDKCore.RouteTemplate": "A route', '    "Nothing": "A route'),
    ("a response code is pinned", '    "PayabliSDKCore.ResponseCode": "A response code',
     '    "Nothing": "A response code'),
    ("a transaction id is pinned", '    "PayabliSDKTapToPay.TransactionId": "A transaction id',
     '    "Nothing": "A transaction id'),
    ("a response is pinned", '    "PayabliSDKCore.PayabliResponse": "A response', '    "Nothing": "A response'),
    ("a kind with no value is not read", "if node is None or node.kind in NO_VALUE_KINDS:", "if node is None:"),
    ("an outlined destroy holds no value", '"OutlinedDestroy", ', ""),
    ("a demangling cache holds no value", '"TypeMetadataDemanglingCache",', ""),
    ("a property descriptor holds no value", '"PropertyDescriptor",\n', "\n"),
    ("a closure is read as the declaration it is in", "            text = rest\n", "            break\n"),
    ("a forwarder and a default argument are read as their declaration", "            text = text[prefix.end():]\n",
     "            break\n"),
    ("a forwarder is read as its declaration", '"partial apply forwarder for |', '"'),
    ("a default argument is read as its declaration", r"|default argument \d+ of ", ""),
    ("a local function is read as the declaration it is in",
     ' or any(child.kind == "LocalDeclName" for child in node.children):', ":"),
    ("a closure's type is skipped whole", "        elif depth == 0 and text.startswith",
     "        elif text.startswith"),
    ("an arrow closes nothing", ' or (text[index] == ">" and text[index - 1] != "-"):', ' or text[index] == ">":'),
    ("the message is read by its name", 'LISTED_MENTION = re.compile(r"appendInterpolation|" + MESSAGE_NAME.pattern + ',
     'LISTED_MENTION = re.compile(r"appendInterpolation" + '),
    ("a hidden value is read", "own and hides_value(node), own", "False, own"),
    ("a parameter's value is read", 'NOT_VALUE_KINDS = frozenset({"DependentGenericSignature",',
     'NOT_VALUE_KINDS = frozenset({"ArgumentTuple", "DependentGenericSignature",'),
    ("a generic value is read", '(node.kind != "ProtocolWitness"\n', '(False\n'),
    ("a witness's own type is not generic", '(node.kind != "ProtocolWitness"\n', '(True\n'),
    ("storage is read", "own and is_storage(node)", "False"),
    ("Swift's own code is not read for its types", "    own = not FOREIGN.match(demangled)\n", "    own = True\n"),
    ("an addressor is storage", '    if node.kind in STORAGE_KINDS:\n        return True',
     '    if False:\n        return True'),
    ("a one-time initialization is storage", ', "GlobalVariableOnceFunction"})', "})"),
    ("a static variable and its writes are storage",
     "        return any(child.kind in WRITING_KINDS for child in node.children)", "        return False"),
    ("a static setter writes storage", 'WRITING_KINDS = frozenset({"Setter", ', "WRITING_KINDS = frozenset({"),
    ("a global variable is storage", 'variable.children[0].kind == "Module"', "False"),
    ("a call around a record from another file is refused",
     '        return f"calls {demangled}, which a vocabulary file defines around a log record"', "        pass"),
    ("only what the vocabulary files define is read for a call around a record", "and raw in context.vocabulary and",
     "and"),
    ("a call to a symbol with no value is not a call around a record",
     "and context.trees[raw].children[0].kind not in NO_VALUE_KINDS):", "):"),
    ("a private name's discriminator is dropped", 'return DISCRIMINATOR.sub(r"(\\g<name> in _)", demangled) in',
     "return demangled in"),
    ("a generic signature's requirements are context",
     'in_signature = in_signature or node.kind == "DependentGenericSignature"', "in_signature = in_signature"),
    ("a declaration's own type is not its context",
     'child.kind not in ("Type", "LabelList", "DependentGenericSignature") or',
     'child.kind not in ("LabelList", "DependentGenericSignature") or'),
    ("an extension is context", 'child.kind not in ("Type", "LabelList", "DependentGenericSignature") or',
     'child.kind not in ("Type", "LabelList", "DependentGenericSignature", "Extension") or'),
    ("identifiers are read", 'names = {node.text} if node.kind == "Identifier" else set()', "names = set()"),
    ("a context naming the vocabulary declares vocabulary",
     "bool(tree and (context_names(tree) | requirement_names(tree)) & VOCABULARY_NAMES)",
     "False"),
    ("PayabliLoggable is a vocabulary name", '{"PayabliLoggable", "PayabliLogMessage", "logDescription"}',
     '{"PayabliLogMessage", "logDescription"}'),
    ("PayabliLogMessage is a vocabulary name", '{"PayabliLoggable", "PayabliLogMessage", "logDescription"}',
     '{"PayabliLoggable", "logDescription"}'),
    ("logDescription is a vocabulary name", '{"PayabliLoggable", "PayabliLogMessage", "logDescription"}',
     '{"PayabliLoggable", "PayabliLogMessage"}'),
    ("a tree's children are kept", "            path[-1].children.append(node)", "            pass"),
    ("an unreadable tree line fails the check",
     '        if match is None or depth > len(path) or (depth == 0) != (match["kind"] == "Global"):',
     "        if match is None:\n            continue\n        if False:"),
    ("a vocabulary object's references are read",
     "problems |= set(foreign_references(name, undefined[path], owners, context)\n", "problems |= set(()\n"),
    ("the sink's references are read", "                        if name in VOCABULARY or name == SINK else ())",
     "                        if name in VOCABULARY else ())"),
    ("another file's symbol is refused", "        if others and demangled not in (SINK_CALLS",
     "        if False and demangled not in (SINK_CALLS"),
    ("the sink may call the category's raw value",
     'SINK_CALLS = {"PayabliSDKCore.PayabliLogger.Category.rawValue.getter : Swift.String"}', "SINK_CALLS = set()"),
    ("the sink calls nothing the others may", "(SINK_CALLS if name == SINK else NUMBER_CALLS)",
     "(SINK_CALLS | NUMBER_CALLS)"),
    ("a descriptor defined as code is not trusted", "                raw not in context.code and tree and",
     "                tree and"),
    ("code is read from the code section", 'code = symbols(paths, ["-U", "-s", "__TEXT", "__text"])',
     'code = symbols(paths, ["-U"])'),
    ("another vocabulary file's symbol is refused", "        for raw, _ in defined[path]:\n            owners",
     "        for raw, _ in defined[path] if name not in VOCABULARY else ():\n            owners"),
    ("the message refers to no other vocabulary file",
     "({name} if name in (MESSAGE_OBJECT, SINK) else VOCABULARY)", "({name} if name == SINK else VOCABULARY)"),
    ("the sink refers to no vocabulary file", "({name} if name in (MESSAGE_OBJECT, SINK) else VOCABULARY)",
     "({name} if name == MESSAGE_OBJECT else VOCABULARY)"),
    ("another vocabulary file may refer to a vocabulary file",
     "({name} if name in (MESSAGE_OBJECT, SINK) else VOCABULARY)", "{name}"),
    ("a type's descriptor may be named", '{"NominalTypeDescriptor", "ProtocolDescriptor"}', '{"ProtocolDescriptor"}'),
    ("a protocol's descriptor may be named", '{"NominalTypeDescriptor", "ProtocolDescriptor"}',
     '{"NominalTypeDescriptor"}'),
    ("the catalog's number may be called",
     'NUMBER_CALLS = {"PayabliSDKCore.PayabliErrorTypeCode.rawValue.getter : Swift.Int"}', "NUMBER_CALLS = set()"),
    ("a member's own same-type requirement is read", "(context_names(tree) | requirement_names(tree))",
     "context_names(tree)"),
    ("only same-type requirements are read in a member's type",
     'if node.kind == "DependentGenericSameTypeRequirement":',
     'if node.kind.startswith("DependentGeneric") and node.kind.endswith("Requirement"):'),
    ("a parameter label is not context", '("Type", "LabelList", "DependentGenericSignature") or',
     '("Type", "DependentGenericSignature") or'),
    ("a generic signature is context only in an extension", 'and node.kind == "Extension"', "and True"),
    ("an extension's generic signature is context", 'and node.kind == "Extension"', "and False"),
    ("a builtin initializer is refused", '    (BUILTIN, "which makes', '    (re.compile("(?!)"), "which makes'),
    ("the builtin rule names only the builtin initializers", r'BUILTIN = re.compile(r"\b_builtin\w*")',
     r'BUILTIN = re.compile(r"\b_(?:builtin\w*|value)\b")'),
    ("inlining is refused", '    (INLINING, "which copies', '    (re.compile("(?!)"), "which copies'),
    ("a transparent function is refused", r'\b_transparent\b|', ""),
    ("a function emitted into its client is refused", r'|\b_alwaysEmitIntoClient\b', ""),
    ("a target folder may have no suffix", r'(?P<name>.+?)(?:-[a-z])?\.build',
     r'(?P<name>.+?)(?:-[a-z]\.build|(?<=\.build))'),
    ("a test bundle folder may have no suffix", r'.+Tests(?:-p)?\.build', r'.+Tests-p\.build'),
    ("a fixtures folder may have no suffix", r'PayabliSDKTestUtils(?:-t)?\.build', r'PayabliSDKTestUtils-t\.build'),
    ("each file is read whole without its comments",
     "        for pattern, why in SOURCE_RULES:\n            for match in pattern.finditer(code):",
     "        for pattern, why in ():\n            for match in pattern.finditer(code):"),
    ("a block comment is blanked", '        elif two == "/*":\n            depth, step = 1, 2',
     '        elif False:\n            depth, step = 1, 2'),
    ("a line comment is blanked", '        elif two == "//":', "        elif False:"),
    ("a nested block comment is followed", '            if two == "/*":\n                depth, step = depth + 1, 2',
     '            if False:\n                depth, step = depth + 1, 2'),
    ("a string's slashes are not a comment", "        elif char == '\"':", "        elif False:"),
    ("a name in backticks is read", r"\.\s*`?(?:package|macro|plugin)`?\s*\(", r"\.\s*(?:package|macro|plugin)\s*\("),
    ("the manifest is read through SwiftPM", "    for problem in manifest_problems(root):", "    for problem in ():"),
    ("the compiled sources are read", "    for problem in compiled_source_problems(folders, root,",
     "    for problem in [] or compiled_source_problems({}, root,"),
    ("a target without one output file map is refused", "        if not isinstance(entries, dict):\n",
     "        if not isinstance(entries, dict):\n            entries = {}\n        if False:\n"),
    ("every compiled source is one the source rules read", "            if real not in read and not (",
     "            if False and not ("),
    ("a compiled path is read once resolved", "os.path.realpath(source) if os.path.isabs(source) else source",
     "source"),
    ("a generated source is the target's own", "not (os.path.dirname(real) == generated and ", "not ("),
    ("only the generated names pass", "os.path.basename(real) in GENERATED", "True"),
    ("a pinned object is compiled from its pinned file",
     "and compiled.get(object_name) != os.path.realpath(root / relative):", "and False:"),
    ("the message's object is required", "for pinned in (SINK, MESSAGE_OBJECT) if pinned not in names]",
     "for pinned in (SINK,) if pinned not in names]"),
    ("a dependency is refused", '                for _ in package.get("dependencies", [])]',
     "                for _ in ()]"),
    ("a target that is not source or tests is refused", 'if kind not in ("regular", "test"):', "if False:"),
    ("a source target is allowed", 'if kind not in ("regular", "test"):', 'if kind not in ("test",):'),
    ("a plugin use is refused", 'if target.get("pluginUsages"):', "if False:"),
    ("unsafe flags SwiftPM reads are refused", """if '"unsafeFlags"' in json.dumps""", "if False and json.dumps"),
    ("an unreadable manifest is refused",
     '            return [f"Package.swift: error: SwiftPM could not read it ({reason}), so what it builds is unknown"]',
     "            return []"),
    ("a NUL is read as a space", '.replace("\\0", " ")', ""),
    ("a space after @ still names inline", r"@\s*inline\b(?!", r"@inline\b(?!"),
    ("a space after @ still names a C binding", r"(?<![\w@])@\s*c\b", r"(?<![\w@])@c\b"),
    ("a space after the dot still names a package call", r"\.\s*`?(?:package|macro|plugin)",
     r"\.`?(?:package|macro|plugin)"),
    ("a one-line string ends at its line break", ''' or (quote == '"' and char == "\\n")''', ""),
    ("a source target named like a test bundle is refused",
     '        if kind != "test" and name.endswith("Tests"):', "        if False:"),
    ("a target with no path is refused", '        if not target.get("path"):\n            # SwiftPM',
     "        if False:\n            # SwiftPM"),
    ("a target's path is resolved before it is compared",
     '(root / target["path"]).resolve() if', '(root / target["path"]) if'),
    ("a source target may not live under Tests", '"regular": SOURCE_FOLDERS,',
     '"regular": (*SOURCE_FOLDERS, "Tests"),'),
    ("a test target may live under Tests", '"test": ("Tests",)}', '"test": ()}'),
    ("a target outside the source folders is refused",
     "        if place and not any(", "        if False and not any("),
    ("a manifest that branches is refused", "            for match in BRANCHES.finditer(code):",
     "            for match in BRANCHES.finditer(''):"),
    ("ProcessInfo is a branch", r'BRANCHES = re.compile(r"\bProcessInfo\b|', 'BRANCHES = re.compile(r"'),
    ("a function always inlined is refused", r'|@\s*inline\b(?!\s*\(\s*never\s*\))', ""),
    ("a function never inlined is allowed", r'@\s*inline\b(?!\s*\(\s*never\s*\))', r'@\s*inline\b'),
    ("source of another package is refused", '    (OTHER_SOURCE, "which compiles',
     '    (re.compile("(?!)"), "which compiles'),
    ("the plugin modules are refused", r'\b(?:CompilerPluginSupport|PackagePlugin)\b|', ""),
    ("another package is refused", "(?:package|macro|plugin)", "(?:macro|plugin)"),
    ("a macro target is refused", "(?:package|macro|plugin)", "(?:package|plugin)"),
    ("a build plugin is refused", "(?:package|macro|plugin)", "(?:package|macro)"),
    ("a selector's type is refused", r'|^type metadata (?:accessor )?for "', '|(?!)"'),
    ("a literal initializer called through its protocol is refused",
     r'|^dispatch thunk of Swift\.ExpressibleBy"', '"'),
    ("only the string literal initializers are refused", "(?:String|ExtendedGraphemeCluster|UnicodeScalar)Literal",
     r"\w*Literal"),
    ("compiler flags are refused", '    (COMPILER_FLAGS, "which passes', '    (re.compile("(?!)"), "which passes'),
    ("a module alias is refused", "unsafeFlags|moduleAliases", "unsafeFlags"),
    ("the manifests are read", "for source in sources + sorted(root.glob(MANIFESTS)):", "for source in sources:"),
    ("a versioned manifest is read", 'MANIFESTS = "Package*.swift"', 'MANIFESTS = "Package.swift"'),
    ("the sink's text is compared", '    (SINK_SOURCE, SINK_SHA256, "SINK_SHA256"),\n', ""),
    ("the message's text is compared", '    (MESSAGE_SOURCE, MESSAGE_SHA256, "MESSAGE_SHA256"),\n', ""),
    ("a closure's own type is read", "    if own and (reason := unlisted_closure(full, inside)):",
     "    if False:"),
    ("a closure's own type naming a record is read",
     '        record = "appendInterpolation" in text or MESSAGE_NAME.search(text)', "        record = False"),
    ("a closure's own hiding type is read", "        if not (record or hides_value(node)):",
     "        if not record:"),
    ("a closure's own type leaves out the declaration it is in", "node.text, node.children[1:])))",
     "node.text, node.children)))"),
    ("a marker before a function is read past",
     "    while markers < len(tree.children) - 1 and", "    while False and markers < len(tree.children) - 1 and"),
    ("a marker's text is dropped before the function's is read",
     "        text = text[prefix.end():] if prefix else text", "        text = text"),
    ("a marker holding its number is read past",
     'all(child.kind == "Number" for child in tree.children[markers].children)', "not tree.children[markers].children"),
    ("the marker merged is read", 're.compile(r"merged |', 're.compile(r"'),
    *((f"the marker {text.strip()} is read", f"|{text}|", "|")
      for text in ("@objc ", "@nonobjc ", "async function pointer to ", "super ")),
    ("the marker dynamic is read", '|dynamic |back', '|back'),
    ("a back deployment thunk's marker is read", "(?:thunk|fallback) for", "(?:fallback) for"),
    ("a back deployment fallback's marker is read", "(?:thunk|fallback) for", "(?:thunk) for"),
    ("an await partial function's marker is read", r"(?:await|suspend) resume", "(?:suspend) resume"),
    ("a suspend partial function's marker is read", r"(?:await|suspend) resume", "(?:await) resume"),
    ("a missing target fails the run", "    if missing:\n        layout =", "    if False:\n        layout ="),
    ("Telemetry is a shipped target", ' "PayabliSDKTelemetry"}', "}"),
    ("a release sink's formats are read", '        if name == SINK and path.parents[3].name.startswith("Release"):',
     "        if False:"),
    ("every conversion in a format is read", 'for match in CONVERSION.finditer(text.replace("%%", "")):',
     'for match in list(CONVERSION.finditer(text.replace("%%", "")))[:1]:'),
    ("a conversion that is not private is refused", '            if "private" not in privacy:',
     "            if False:"),
    ("a release sink with no format is refused", "            if clear is None:", "            if False:"),
    ("the sink must call the unified log", "        if name == SINK and not any(", "        if False and not any("),
    ("a C writer is refused", "        if function in C_WRITERS or function.startswith(C_PREFIXES):",
     "        if False:"),
    ("a C name loses its Mach-O underscore", 'symbol[1:] if symbol.startswith("_") else symbol', "symbol"),
    ("a Swift symbol is no C name", '    if symbol.startswith(("_$s", "$s")):\n        return None\n', ""),
    ("the initializer stub is allowed", '"_swift_stdlib_reportUnimplementedInitializerInFile", ', ""),
    ("a symbol the allowed list does not name is refused",
     "    if function is not None and raw not in context.allowed and", "    if False and"),
    ("a retain or release register variant is allowed by shape", r'_objc_(?:retain|release)_x\d+|', ""),
    ("a Swift retain or release register variant is allowed by shape", r'|_swift_(?:retain|release)_x\d+', ""),
    ("a Swift register variant ends in its number", r'_swift_(?:retain|release)_x\d+',
     r'_swift_(?:retain|release)_x\w+'),
    ("a module outside MODULES is refused", "    if unknown:", "    if False:"),
    ("the SDK's own modules are allowed", "frozenset(name.split(\"/\")[0] for name, _ in shipped)", "frozenset()"),
    ("Swift is a measured module", '"Swift", "SwiftUI"', '"SwiftUI"'),
    ("Foundation is a measured module", '"Dispatch", "Foundation"', '"Dispatch"'),
    ("Debug is read", '"Debug-iphonesimulator", "Release-iphoneos"', '"Release-iphoneos"'),
    ("Release for a device is read", '"Release-iphoneos", "Release-iphonesimulator")', '"Release-iphonesimulator")'),
    ("Release for the simulator is read", ', "Release-iphonesimulator")', ")"),
    ("a missing allowed list fails the run",
     '        print(f"error: {ALLOWED_FILE} is missing", file=sys.stderr)\n        return 1\n', "        return 0\n"),
    ("the demangler's count is compared", "    if len(demangled) != len(unique):",
     "    demangled += unique[len(demangled):]\n    if False:"),
    ("a failing tool fails the run", "    if result.returncode:\n        raise", "    if False:\n        raise"),
    ("every source rule is applied to each line",
     "            for pattern, why in SOURCE_RULES:\n                if match := pattern.search(line):",
     "            for pattern, why in SOURCE_RULES[:0]:\n                if match := pattern.search(line):"),
    ("a binding attribute is refused", "    (BINDING, ", "    (re.compile(r\"(?!)\"), "),
    ("_silgen_name is a binding", 'BINDING = re.compile(r"_silgen_name|', 'BINDING = re.compile(r"'),
    ("_cdecl is a binding", "|_cdecl|", "|"),
    ("_extern is a binding", "|_extern\\b|", "|"),
    ("@c is a binding", '|(?<![\\w@])@\\s*c\\b")', '")'),
    ("a shims module is refused", "    (SHIMS, ", "    (re.compile(r\"(?!)\"), "),
    ("a runtime lookup is refused", "    (RUNTIME_LOOKUP, ", "    (re.compile(r\"(?!)\"), "),
    ("every runtime lookup is refused", 'RUNTIME_LOOKUP = re.compile(r"\\b_getTypeByMangledNameIn\\w*")',
     'RUNTIME_LOOKUP = re.compile(r"\\b_getTypeByMangledNameInContext")'),
    ("a shims module's name ends the word", 'SHIMS = re.compile(r"\\b\\w*Shims\\b")',
     'SHIMS = re.compile(r"\\b\\w*Shims")'),
    ("_typeByName is a lookup", ', "Swift._typeByName")', ")"),
    ("@code is not @c", '@\\s*c\\b")', '@\\s*c")'),
    ("Sources is read", 'SOURCE_FOLDERS = ("Sources", "ThirdParty")', 'SOURCE_FOLDERS = ("ThirdParty",)'),
    ("ThirdParty is read", 'SOURCE_FOLDERS = ("Sources", "ThirdParty")', 'SOURCE_FOLDERS = ("Sources",)'),
    ("name Swift._replPrintLiteralString", '"Swift._replPrintLiteralString", ', ""),
    ("name Swift._replDebugPrintln", '"Swift._replDebugPrintln", ', ""),
    ("name Swift.String._dump", '"Swift.String._dump",', ""),
    ("a selector made through its literal conformance is a lookup", " or SELECTOR_LITERAL.search(demangled)", ""),
    ("_implements is a binding", "|_implements\\b|", "|"),
    ("_dynamicReplacement is a binding", '|_dynamicReplacement\\b"', '"'),
    ("@abi is a binding", 'r"|(?<![\\w@])@\\s*abi\\b|', 'r"|'),
    ("name __C.OS_dispatch_io", ', "__C.OS_dispatch_io",', ","),
    ("a selector made from a string is refused", "SWIFT_LOOKUP.search(demangled) or ", ""),
    ("a referenced selector counts as a call",
     '        undefined[path] += [(f"_objc_msgSend${name}", f"_objc_msgSend${name}") for name in names]\n', ""),
    ("a superclass send must have a selector", '        if not names and any(raw.startswith("_objc_msgSendSuper")',
     '        if False and any(raw.startswith("_objc_msgSendSuper")'),
    ("the os module is the unified log's", 'or "os" in context.modules.get(raw, set())):', "or False):"),
    ("only a test bundle is skipped", 'r".+Tests(?:-p)?\\.build|', 'r".+Tests(?:-.)?\\.build|'),
    ("the test fixtures are skipped", '|PayabliSDKTestUtils(?:-t)?\\.build")', '")'),
    ("a symbol may hold a colon and a space", '        path, _, symbol = line.partition(": ")',
     '        path, _, symbol = line.partition(": ")\n        symbol = symbol.rpartition(": ")[2]'),
    ("private declarations are read", 'defined = symbols(paths, ["-u"]), symbols(paths, ["-U"])',
     'defined = symbols(paths, ["-u"]), symbols(paths, ["-g", "-U"])'),
    ("vocabulary outside its files is refused", "    if name not in VOCABULARY:\n        problems +=",
     "    if False:\n        problems +="),
    ("a message member outside the allowed ones is refused",
     "    if name not in VOCABULARY and member and member", "    if False and member and member"),
    ("a message member is compared whole", 'member["member"] not in ALLOWED_MEMBERS:',
     'not member["member"].startswith(tuple(m.split("(")[0] + "(" for m in ALLOWED_MEMBERS)):'),
    ("the literal initializer is allowed",
     '    "init(stringLiteral: Swift.StaticString) -> PayabliSDKCore.PayabliLogMessage",\n', ""),
    ("the interpolation initializer is allowed",
     '    "init(stringInterpolation: PayabliSDKCore.PayabliLogMessage.StringInterpolation) -> "\n', '    "x"\n'),
    ("an interpolation's start is allowed", '    "StringInterpolation.init(literalCapacity:',
     '    "x" "StringInterpolation.init('),
    ("a literal part is allowed", '    "StringInterpolation.appendLiteral(Swift.StaticString) -> ()",\n', ""),
    ("an interpolation is allowed", '}) | {f"StringInterpolation.{signature}" for signature in INTERPOLATIONS}', "})"),
    ("joining is allowed", '    "+ infix(PayabliSDKCore.PayabliLogMessage, PayabliSDKCore.PayabliLogMessage)',
     '    "x" "+ infix(PayabliSDKCore.PayabliLogMessage, PayabliSDKCore.PayabliLogMessage)'),
    ("prefix asl_", '"asl_", ', ""),
    ("prefix _simple_asl", '"_simple_asl", ', ""),
    ("prefix _CFLog", '"_CFLog", ', ""),
    ("prefix swift_report", '"swift_report", ', ""),
    ("prefix _swift_stdlib_report", '"_swift_stdlib_report", ', ""),
    ("a bare send is kept when no selector is read", "        if names:\n            # An older",
     "        if True:\n            # An older"),
    ("a bare send is dropped only with its selectors read",
     '[(raw, name) for raw, name in undefined[path] if raw != "_objc_msgSend"]', 'undefined[path]'),
    ("prefix objc_msgSend$performSelector", ', "objc_msgSend$performSelector"', ""),
    ("prefix os_log", '"os_log", ', ""),
    ("prefix os_signpost", '"os_signpost", ', ""),
    ("prefix os_activity", '"os_activity", ', ""),
    ("prefix os_trace", '"os_trace", ', ""),
    ("prefix os_state", ', "os_state"', ""),
    ("variant UNIX2003", "UNIX2003|", ""),
    ("variant DARWIN_EXTSN", "DARWIN_EXTSN|", ""),
    ("variant NOCANCEL", "NOCANCEL|", ""),
    ("variant INODE64", "INODE64|", ""),
    ("variant 1050", "|1050", ""),
] + [(f"name {name}", f'"{name}",', "") for name in C_NAMES + LOOKUP_NAMES + SWIFT_NAMES]


STORAGE_TEST = REPO / "Tests/PayabliSDKCrossCapabilityTests/LoggableStorageTests.swift"


def listed_types() -> tuple[bool, str]:
    """Compare the check's LOGGABLE_TYPES with the list the storage test builds values of.

    - Returns: whether the two lists are the same, and both lists.
    """
    check = re.search(r"^LOGGABLE_TYPES = frozenset\(\{(?P<body>[^}]*)\}\)", CHECK.read_text(encoding="utf-8"), re.M)
    checked = set(re.findall(r'"([^"]+)"', check["body"])) if check else set()
    text = STORAGE_TEST.read_text(encoding="utf-8")
    block = re.search(r"static let loggableTypes: Set<String> = \[(?P<body>[^\]]*)\]", text)
    tested = set(re.findall(r'"([^"]+)"', block["body"])) if block else set()
    return checked == tested, f"check: {sorted(checked)}\ntest: {sorted(tested)}"


# A broken check that crashed or ran out of time refused nothing: every case it fails is a failure to run.
CRASHED = re.compile(r"^Traceback \(most recent call last\):|^the check ran past \d+ seconds"
                     r"|^the check exited with status", re.MULTILINE)


def part_of_mutations(text: str) -> tuple[int, int]:
    """Read `INDEX/TOTAL`, the part of MUTATIONS to break.

    - Parameter text: the argument, such as `0/4` for the first of four parts.
    - Returns: the index and the total.
    """
    match = re.fullmatch(r"([0-9]+)/([0-9]+)", text)
    index, total = (int(match[1]), int(match[2])) if match else (0, 0)
    if index >= total or total > len(MUTATIONS):
        raise argparse.ArgumentTypeError(f"{text!r} is not INDEX/TOTAL, with INDEX from 0 to TOTAL - 1 "
                                         f"and TOTAL at most {len(MUTATIONS)}")
    return index, total


def part_to_break(arguments: list[str]) -> tuple[int, int] | None:
    """Read the command line. An argument it does not know stops the run.

    - Parameter arguments: the command line, without the script's name.
    - Returns: the part of MUTATIONS to break, or None to break nothing.
    """
    parser = argparse.ArgumentParser(description="Test Scripts/check-log-symbols.py.", allow_abbrev=False)
    parser.add_argument("--mutate", nargs="?", type=part_of_mutations, const=(0, 1), metavar="INDEX/TOTAL",
                        help="break each guarantee of the check too, or one part of them")
    return parser.parse_args(arguments).mutate


def mutations_in(part: tuple[int, int]) -> list[tuple[str, str, str]]:
    """List one part of MUTATIONS.

    - Parameter part: the part's index and the number of parts.
    - Returns: every mutation whose place in the list belongs to that part.
    """
    index, total = part
    return MUTATIONS[index::total]


def argument_cases() -> list[tuple[str, bool, str]]:
    """Check what each command line breaks, and that the parts of the list together are the list.

    - Returns: a label, whether the case passed and its detail, for each case.
    """
    def broken_by(arguments: list[str]) -> list[tuple[str, str, str]] | None:
        part = part_to_break(arguments)
        return mutations_in(part) if part else None

    def refused(arguments: list[str]) -> bool:
        try:
            with contextlib.redirect_stderr(io.StringIO()):
                part_to_break(arguments)
        except SystemExit as stop:
            return stop.code == 2
        return False

    results = [("no argument breaks nothing", broken_by([]) is None, ""),
               ("--mutate breaks every rule", broken_by(["--mutate"]) == MUTATIONS, "")]
    for total in (1, 4, 5, len(MUTATIONS)):
        parts = [broken_by(["--mutate", f"{index}/{total}"]) or [] for index in range(total)]
        results.append((f"{total} parts break every rule once",
                        all(parts) and sorted(sum(parts, [])) == sorted(MUTATIONS), str([len(part) for part in parts])))
    results += [(f"{shlex.join(arguments)} is refused", refused(arguments), "") for arguments in (
        ["--mutate", "4/4"], ["--mutate", "0/0"], ["--mutate", "1"], ["--mutate", "0/4/4"], ["--mutate", ""],
        ["--mutate=-1/4"], ["--mutate", f"0/{len(MUTATIONS) + 1}"], ["--mutat"], ["mutate"])]
    return results


def mutate(mutations: list[tuple[str, str, str]], objects: dict[str, Path], work: Path,
           baseline: dict[str, bool]) -> list[str]:
    source = CHECK.read_text(encoding="utf-8")

    def one(mutation: tuple[str, str, str]) -> str | None:
        guarantee, text, replacement = mutation
        if source.count(text) != 1:
            return f"{guarantee}: its text occurs {source.count(text)} times in the check"
        folder = Path(tempfile.mkdtemp(dir=work))
        check = folder / CHECK.name
        broken = source.replace(text, replacement)
        try:
            compile(broken, CHECK.name, "exec")
        except SyntaxError as error:
            return f"{guarantee}: the broken check does not parse ({error.msg}), so no rule is tested"
        check.write_text(broken, encoding="utf-8")
        results = run_cases(check, objects, folder, baseline)
        if all(ok == baseline[label] for label, ok, _ in results):
            return f"{guarantee}: no case noticed"
        crash = next((output for _, _, output in results if CRASHED.search(output)), None)
        if crash:
            return f"{guarantee}: the broken check crashed or timed out rather than refusing a case:\n{crash}"
        return None

    with ThreadPoolExecutor(max_workers=6) as pool:
        return [problem for problem in pool.map(one, mutations) if problem]


def main() -> int:
    part = part_to_break(sys.argv[1:])
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        CASES.extend(generated_cases())
        objects = build_objects(work)
        results = run_cases(CHECK, objects, work)
        results += [(f"{symbol} demangles to {name}", names_its_symbol(name, symbol), symbol)
                    for name, symbol in SWIFT_SYMBOLS.items()]
        results.append(("LOGGABLE_TYPES is the list the storage test builds", *listed_types()))
        results += argument_cases()
        # A check that crashed can still print a refusal's text in its traceback, so a crash fails the case.
        results = [(label, ok and not CRASHED.search(output), output) for label, ok, output in results]
        failed = [(label, output) for label, ok, output in results if not ok]
        for label, ok, _ in results:
            print(f"{'ok  ' if ok else 'FAIL'} {label}")
        for label, output in failed:
            print(f"\n--- {label}\n{output}")
        if failed:
            print(f"\n{len(failed)} of {len(results)} cases failed")
            return 1
        print(f"\n{len(results)} cases passed")
        if part:
            mutations = mutations_in(part)
            problems = mutate(mutations, objects, work, {label: ok for label, ok, _ in results})
            for problem in problems:
                print(f"SURVIVED {problem}")
            print(f"{len(mutations) - len(problems)} of {len(mutations)} mutations caught"
                  f" (part {part[0]}/{part[1]} of {len(MUTATIONS)})")
            return 1 if problems else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())

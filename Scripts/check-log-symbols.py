#!/usr/bin/env python3
"""Fail when the compiled SDK can write to the log or the console anywhere but the unified-log sink, or when a file
outside the three that declare it widens what a log record may hold.

It reads the arm64 object files the builds in CONFIGURATIONS leave, one per source file, so code that only a device,
the simulator, Debug or Release compiles is read too. A call into another file or module is an undefined symbol of
the caller's object, and a declaration is a defined one, so an attribute, an access level, a re-exporting import, a
comment that switches a lint rule off, or a vendored or linked folder hides neither. What objects cannot show is a
call that reaches an allowed runtime function from code that is not the compiler's: a listed symbol called with
arguments the compiler would not pass, a function named after another module's, or a standard-library function bound
to the runtime's symbol. Each needs a name in SOURCE_RULES, so shipped source may hold none of them.

The checks:
  * no object but the sink's calls a unified-log function or the `os` module;
  * no object calls a function in WRITERS, C_WRITERS, LOOKUPS or SWIFT_LOOKUPS, or one starting with a prefix in
    C_PREFIXES;
  * no object calls a symbol that is not Swift's unless log-symbols-allowed.txt lists it, so a C function or a
    selector this file does not name is refused until someone reads it. A selector in an object's
    `__objc_selrefs`, which a `super` call or a `#selector` names, counts as a call of its stub;
  * no object calls a Swift symbol of a module outside MODULES. A Swift writer inside those modules is refused only
    when WRITERS names it, so a module joins MODULES after its writers are listed;
  * no Swift file under SOURCE_FOLDERS, and no package manifest, holds a name in SOURCE_RULES, even in a comment;
  * only the three vocabulary files define a `PayabliLoggable` conformance, a `logDescription`, a member of
    `PayabliLogMessage` or of its interpolation type, or a declaration whose `where` clause makes a type the same as
    one of them; and those files refer to nothing another SDK file defines, and the message's file to nothing another
    vocabulary file defines either, but a type's or a protocol's descriptor and the numbers in NUMBER_CALLS, so what
    they log is written in them and what the pinned message runs is in its pinned text;
  * the sink refers to nothing another SDK file defines but a descriptor and the category's raw value in SINK_CALLS,
    a descriptor counting only when no object defines its symbol as code;
  * every other file calls only the `PayabliLogMessage` members ALLOWED_MEMBERS lists whole: the ones a literal with
    interpolation compiles to, and `+`;
  * no file calls, and no vocabulary file defines, an interpolation of the message in any form (one that throws, is
    asynchronous or returns a value, or one in an extension of `StringInterpolationProtocol`) that INTERPOLATIONS
    does not list whole;
  * only the files TYPE_RULES names call each member it lists, whole, of a type a record shows, and no file calls a
    member it leaves out; only the files DECODER_RULES names decode a value read from the service's answer, or a type
    that stores one; only the types in LOGGABLE_TYPES conform to `PayabliLoggable`, and none of them to
    `CustomReflectable`, so the storage tests walk what each stores;
  * every symbol a vocabulary file defines is one VOCABULARY_DEFINITIONS lists whole when it names an interpolation,
    the message or its interpolation type, a route, a response code, a transaction id or a response; when, written in
    the SDK, it takes or returns a value of an existential, opaque or generic type (a closure or `inout` parameter
    hands one back); or when it is a static or global variable, its storage or a write to it. Those are the
    interpolations, the one initializer MADE_BY names for each value, the decline's stored code (HELD, in a vocabulary
    file the one stored property outside those types that keeps such a value), and the values' own accessors,
    witnesses, private helpers and constants. A kind that holds no code able to make a value (NO_VALUE_KINDS:
    metadata, descriptors, witness tables, caches, the compiler's copies and destroys) is not read, and a closure, a
    local function, a forwarder or a default argument is read as the declaration it is in;
  * no other file calls a symbol a vocabulary file defines that names the message, unless it is a member of the
    message ALLOWED_MEMBERS lists, so a function or an extension of another type cannot make a record from text;
  * every Swift source a shipped target's output file map names is, once its links and `..` are resolved, a file
    under SOURCE_FOLDERS the source rules read, or one of the target's own GENERATED sources; and the sink's and the
    message's objects are compiled from the pinned files;
  * the sink's text, and the message's, is the one this check was last changed against. The message's file alone can
    reach the text a record stores, so a record it hands out in a type whose symbols never name the message (an enum
    payload, a `Mirror`, a type-erased box, a closure inside a listed declaration) is read by whoever reviews the
    change to it, not by the symbol rules.

What it does not see: a write to a file, such as one opened at `/dev/stderr`, a message the Swift runtime prints
about a misuse, such as a crash or a checked continuation never resumed, with a string the caller passed, a value or a
function pointer made by reinterpreting memory (`unsafeBitCast`, `load(as:)`), a call a vocabulary declaration makes
through a protocol on a value whose type it does not name, a class's method table or a function value it did not
make, a stored property or an enum payload of a type another file declares, which it reads with no call, a
conformance or a description the runtime finds while it runs, as `String(describing: Optional(value))` makes it do
for a type the file names (no code here does that today; a later change narrows the vocabulary to the logging files
and refuses those lookups there), JSON a file DECODER_RULES lists builds itself and then decodes, a type such a file
declares around a pinned value and another file decodes, unless DECODER_RULES lists it too, a value a vocabulary file
decodes from a decoder it builds itself, text a vocabulary file reads from the system (the environment, user
defaults, a file) into a value it logs, compiler flags passed outside the manifest, a manifest that adds a target in
another language, a `typealias` another file declares for a literal type, which compiles to no symbol, the fixtures
target TEST_ONLY skips, if a product linked it, the text of a GENERATED source, code compiled only for x86_64, and
what an edit to the message's file does: the pin says only that it changed.

Nor does it see a type found to be decodable while the code runs (`as? any Decodable.Type`), which DECODER_RULES
cannot pin; a `ResponseCode` or `TransactionId` decoded that way still holds only numbers and is written through its
own shape check.

    python3 Scripts/check-log-symbols.py <derived data path> [repository root]
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

SINK_SOURCE = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
SINK_SHA256 = "e216bdb49ace3835d63d2b69809c12a805b0d0fe6575578d5e15a0dfc8c1dc25"
# The message's file alone can set a record's text, so a change to it is reviewed with this check, as the sink's is.
MESSAGE_SOURCE = "Sources/PayabliSDKCore/Logging/PayabliLogMessage.swift"
MESSAGE_SHA256 = "9f84cdacef65ee372e68c27e80b79f95f14144847557a4a738e8cec793bf4b1e"
PINNED_SOURCES = (
    (SINK_SOURCE, SINK_SHA256, "SINK_SHA256"),
    (MESSAGE_SOURCE, MESSAGE_SHA256, "MESSAGE_SHA256"),
)
SINK = "PayabliSDKCore/UnifiedLogSink.o"
# The other file's code the sink calls: the category's raw value, which names the record's category.
SINK_CALLS = {"PayabliSDKCore.PayabliLogger.Category.rawValue.getter : Swift.String"}
# The pinned message's object, which refers to nothing another SDK file defines, the other vocabulary files included.
MESSAGE_OBJECT = "PayabliSDKCore/PayabliLogMessage.o"
VOCABULARY = {MESSAGE_OBJECT, "PayabliSDKCore/PayabliError.o",
              "PayabliSDKTapToPay/LoggableVocabularies.o"}
SHIPPED = {"PayabliCardReaderCore", "PayabliSDKCore", "PayabliSDKPayIn", "PayabliSDKTapToPay", "PayabliSDKTelemetry"}
# Each build the check needs. Release is built without optimization, so the objects hold the SDK's own calls rather
# than framework code inlined into them. Only arm64 is read: an x86_64 object names no selector in its calls.
CONFIGURATIONS = ("Debug-iphonesimulator", "Release-iphoneos", "Release-iphonesimulator")
OBJECTS = "Build/Intermediates.noindex/*.build/{configuration}/*.build/Objects-normal/arm64/*.o"
# Beside a target's objects, the build's map from each Swift source it compiled to that source's object.
OUTPUT_FILE_MAP = "*-OutputFileMap.json"
# The sources the build writes into a target's own DerivedSources folder: the resource bundle's accessor and the
# asset catalog's symbols.
GENERATED = {"resource_bundle_accessor.swift", "GeneratedAssetSymbols.swift"}
BUILDS = (
    "xcodebuild build-for-testing -scheme PayabliSDK-Package -destination 'platform=iOS Simulator,name=<device>' "
    "-derivedDataPath <path>, and for each of 'generic/platform=iOS' and 'generic/platform=iOS Simulator': "
    "xcodebuild build -scheme PayabliSDK-Package -configuration Release -destination <it> -derivedDataPath <path> "
    "SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=singlefile"
)
# Xcode 27 names a target's folder `<target>-t.build` (`-p` for a test bundle); an older Xcode may leave out the
# suffix, so it is optional.
TARGET = re.compile(r"(?P<name>.+?)(?:-[a-z])?\.build")
# A test bundle is a product of its own; the fixtures target is a target that only test bundles link.
TEST_ONLY = re.compile(r".+Tests(?:-p)?\.build|PayabliSDKTestUtils(?:-t)?\.build")

# The unified log's C functions, by prefix, and its Swift module. Only the sink calls them.
UNIFIED_LOG_PREFIXES = ("os_log", "os_signpost", "os_activity", "os_trace", "os_state")
# A conversion in a unified-log format, with its privacy in braces when it has one. `%%` is a literal percent sign.
CONVERSION = re.compile(r"%(?:\{(?P<privacy>[^}]*)\})?[-+ #0-9.*'lhqLztj]*[A-Za-z@]")
# C names, without the leading underscore Mach-O adds. A C function answers to `@_silgen_name` whether or not any
# module declares it, so these are refused in every object, the sink's included.
C_WRITERS = {
    "NSLog", "NSLogv", "CFLog", "CFLogv", "syslog", "vsyslog", "puts", "putc", "putchar", "putc_unlocked",
    "putchar_unlocked", "printf", "vprintf", "fprintf", "vfprintf", "fputs", "fputc", "fwrite", "perror", "CFShow",
    "CFShowStr", "write", "pwrite", "writev", "dprintf", "vdprintf", "fdopen", "funopen", "__stdoutp", "__stderrp",
    "syscall", "__syscall", "OBJC_CLASS_$_NSFileHandle",
}
C_PREFIXES = ("asl_", "_simple_asl", "_CFLog", "swift_report", "_swift_stdlib_report", "objc_msgSend$performSelector")
# These report an initializer a class inherits and does not implement, from the standard library's stub for one, which
# passes static strings. Swift code reaches them through a BINDING attribute, a SHIMS module, or the standard
# library's `_unimplementedInitializer`, which stops the app right after it reports: a crash, a stated limit.
C_ALLOWED = {"_swift_stdlib_reportUnimplementedInitializerInFile", "_swift_stdlib_reportUnimplementedInitializer"}
# Attributes that bind a declaration to a symbol by name, or give it a name or a role its own name does not show.
BINDING = re.compile(r"_silgen_name|_cdecl|_extern\b|_implements\b|_dynamicReplacement\b"
                     r"|(?<![\w@])@\s*abi\b|(?<![\w@])@\s*c\b")
# The runtime's shims modules, such as `SwiftShims`, declare functions the compiler's code calls, the reporters above
# among them.
SHIMS = re.compile(r"\b\w*Shims\b")
# The standard library's functions bound to a runtime symbol the allowed list holds. These find a type by its mangled
# name. The others in the interfaces of the modules in MODULES read or write a key path, report a throw, or run an
# actor or a task.
RUNTIME_LOOKUP = re.compile(r"\b_getTypeByMangledNameIn\w*")
# The standard library's builtin literal initializers, such as `StaticString(_builtinUnicodeScalarLiteral:)`, the only
# public way to make a literal-only type from a value.
BUILTIN = re.compile(r"\b_builtin\w*")
# Attributes that copy a function's body into its caller's object, so the call leaves no symbol behind. Any
# `@inline` but `@inline(never)` on one line is refused, however it is spelled or split.
INLINING = re.compile(r"\b_transparent\b|\b_alwaysEmitIntoClient\b|@\s*inline\b(?!\s*\(\s*never\s*\))")
# Settings that pass the compiler a flag or rename a module, past every rule above.
COMPILER_FLAGS = re.compile(r"\b(?:unsafeFlags|moduleAliases)\b")
# What compiles source these checks do not read: another package, a macro, or a plugin that writes source at build time.
OTHER_SOURCE = re.compile(r"\b(?:CompilerPluginSupport|PackagePlugin)\b|\.\s*`?(?:package|macro|plugin)`?\s*\(")
# What a Swift file under SOURCE_FOLDERS may not name, even in a comment, and why.
SOURCE_RULES = (
    (BINDING, "which binds a symbol by name, or names one differently from its source, past the checks. Use a "
              "plain declaration instead"),
    (SHIMS, "a runtime shims module, which declares functions only the compiler's code calls. Use the standard "
            "library instead"),
    (RUNTIME_LOOKUP, "which finds a type by its mangled name through a runtime function allowed for the compiler. "
                     "Name the type in code instead"),
    (BUILTIN, "which makes a literal-only type, such as StaticString, from a runtime value. Write a literal instead"),
    (INLINING, "which copies a function's body into another file's object, past the vocabulary check. Call it "
               "instead"),
    (COMPILER_FLAGS, "which passes the compiler a flag or renames a module past these checks. Change the code "
                     "instead"),
    (OTHER_SOURCE, "which compiles source these checks do not read. Write it in SOURCE_FOLDERS instead"),
)
SOURCE_FOLDERS = ("Sources", "ThirdParty")
# The package manifests, read with SOURCE_RULES too.
MANIFESTS = "Package*.swift"
# Where each kind of target's sources may live: shipped code only where the source rules read it.
TARGET_FOLDERS = {"regular": SOURCE_FOLDERS, "test": ("Tests",)}
# SwiftPM reads a manifest once, on one machine; a manifest that branches on where it runs can build something else
# elsewhere.
BRANCHES = re.compile(r"\bProcessInfo\b|\bContext\s*\.|#\s*if\b|\bgetenv\b")
# Every symbol that is not Swift's, measured from the builds above. A register variant of an Objective-C or a Swift
# retain or release, and a module's autolink marker, differ by compiler and are allowed by shape.
ALLOWED_FILE = "Scripts/log-symbols-allowed.txt"
ALLOWED_SHAPE = re.compile(r"_objc_(?:retain|release)_x\d+|_swift_(?:retain|release)_x\d+|__swift_FORCE_LOAD_\$_\w+")
# The modules the SDK's Swift symbols come from, measured, besides its own targets. `os` is the sink's alone, which
# the unified-log rule decides.
MODULES = {
    "Combine", "CoreGraphics", "CryptoKit", "Dispatch", "Foundation", "Network", "ObjectiveC", "ProximityReader",
    "Swift", "SwiftUI", "__C", "__C_Synthesized", "os", "Builtin",
}
LOOKUPS = {
    "dlsym", "dlvsym", "dlopen", "NSAddressOfSymbol", "NSLookupSymbolInImage", "NSLookupAndBindSymbol",
    "CFBundleGetFunctionPointerForName", "CFBundleGetFunctionPointersForNames", "CFBundleGetDataPointerForName",
    "CFBundleGetDataPointersForNames", "NSSelectorFromString", "sel_registerName", "sel_getUid", "objc_getClass",
    "objc_lookUpClass", "objc_getRequiredClass", "objc_msgSend",
}
# A Darwin variant of a C function carries one of these after its name.
DARWIN_VARIANT = re.compile(r"(?:\$(?:UNIX2003|DARWIN_EXTSN|NOCANCEL|INODE64|1050))+$")
# Swift declarations, as the demangler names them, that write to the log, the console or a file descriptor: every one
# in the public interfaces of the modules in MODULES, swept for any name holding print, dump, log, repl, trace, write
# or a standard stream. A write to a file by its path is a stated limit, and a network send is not a write to the log.
# Combine's `print` operator returns a `Publishers.Print`, and `DispatchIO` is `__C.OS_dispatch_io`.
WRITERS = (
    "Swift.print", "Swift.debugPrint", "Swift.dump", "Swift._print_unlocked", "Swift._debugPrint_unlocked",
    "Swift._replPrintLiteralString", "Swift._replDebugPrintln", "Swift.String._dump",
    "Foundation.NSLog", "Darwin.stdout", "Darwin.stderr",
    "MetricKit.mxSignpost", "SwiftUI.View._printChanges",
    "SwiftUI.View._logChanges", "SwiftUI.ViewModifier._printChanges", "SwiftUI.ViewModifier._logChanges",
    "Combine.Publishers.Print", "__C.NSFileHandle", "__C.OS_dispatch_io",
)
# These make a selector or find a type from a runtime string, as `sel_registerName` and `objc_getClass` do.
# RUNTIME_LOOKUP names the others, which compile to a call of a runtime symbol.
SWIFT_LOOKUPS = ("ObjectiveC.Selector.init", "Swift._typeByName")
SWIFT_LOOKUP = re.compile(rf"(?<![\w.])(?:{'|'.join(re.escape(name) for name in SWIFT_LOOKUPS)})(?=[(<.\s]|$)")
# A selector made from a string through its literal conformance, as `T(stringLiteral:)` in a generic function or on
# an opened existential does: the conformance, the selector's type, and the literal initializers called through a
# protocol.
SELECTOR_LITERAL = re.compile(r"ObjectiveC\.Selector : Swift\.ExpressibleBy|^type metadata (?:accessor )?for "
                              r"ObjectiveC\.Selector$|^dispatch thunk of Swift\.ExpressibleBy"
                              r"(?:String|ExtendedGraphemeCluster|UnicodeScalar)Literal\.init")
WRITER = re.compile(rf"(?<![\w.])(?:{'|'.join(re.escape(name) for name in WRITERS)})(?=[(<.\s]|$)")

# The names that say what a log record may hold. A declaration whose context names one, in a `where` clause too,
# extends what may be logged.
VOCABULARY_NAMES = {"PayabliLoggable", "PayabliLogMessage", "logDescription"}
# What a vocabulary file may refer to that another SDK file defines: the descriptor of a type it conforms, or of a
# protocol one of its types conforms to.
DESCRIPTOR_KINDS = {"NominalTypeDescriptor", "ProtocolDescriptor"}
# The functions of other files a vocabulary file may call. Each returns a number, which any log record may hold.
NUMBER_CALLS = {"PayabliSDKCore.PayabliErrorTypeCode.rawValue.getter : Swift.Int"}
# One line of the demangler's tree: its depth, its kind, and the name or index it holds.
TREE_LINE = re.compile(r'(?P<indent>(?:  )*)kind=(?P<kind>\w+)(?:, text="(?P<text>.*)"|, index=-?\d+)?')
MESSAGE = "PayabliSDKCore.PayabliLogMessage."
MESSAGE_MEMBER = re.compile(rf"(?<![\w.]){re.escape(MESSAGE)}(?P<member>.*)")
# The interpolations a record may be built with, as the demangler writes them, effects and result included. Any other
# one, defined in a vocabulary file or called from anywhere, is refused, so a new overload cannot take text into a
# record.
INTERPOLATIONS = frozenset({
    "appendInterpolation(Swift.Int) -> ()", "appendInterpolation(Swift.Int?) -> ()",
    "appendInterpolation(Swift.Double) -> ()", "appendInterpolation(__C.NSDecimal) -> ()",
    "appendInterpolation(Swift.Bool) -> ()", "appendInterpolation(PayabliSDKCore.PayabliLogMessage) -> ()",
    "appendInterpolation<A where A: PayabliSDKCore.PayabliLoggable>(A) -> ()",
    "appendInterpolation<A where A: PayabliSDKCore.PayabliLoggable>([A]) -> ()",
})
LISTED_INTERPOLATIONS = frozenset(f"{MESSAGE}StringInterpolation.{signature}" for signature in INTERPOLATIONS)
# A symbol naming an interpolation and either of these is one of the message's, whether declared on its interpolation
# type or in an extension of the protocol, constrained to it or not: an unconstrained one is every interpolation's.
MESSAGE_INTERPOLATION = re.compile(r"(?<![\w.])(?:PayabliSDKCore\.PayabliLogMessage"
                                   r"|Swift\.StringInterpolationProtocol)\b")
# The members of the message every other file may call: the ones a literal with interpolation compiles to, and `+`.
ALLOWED_MEMBERS = frozenset({
    "init(stringLiteral: Swift.StaticString) -> PayabliSDKCore.PayabliLogMessage",
    "init(stringInterpolation: PayabliSDKCore.PayabliLogMessage.StringInterpolation) -> "
    "PayabliSDKCore.PayabliLogMessage",
    "StringInterpolation.init(literalCapacity: Swift.Int, interpolationCount: Swift.Int) -> "
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation",
    "StringInterpolation.appendLiteral(Swift.StaticString) -> ()",
    "+ infix(PayabliSDKCore.PayabliLogMessage, PayabliSDKCore.PayabliLogMessage) -> PayabliSDKCore.PayabliLogMessage",
}) | {f"StringInterpolation.{signature}" for signature in INTERPOLATIONS}
# Who may call what of a type whose values a record shows. Each member pattern, matched whole, names the objects that
# may call it, or EVERY; a member no pattern matches is refused, so a new initializer or member is refused until it is
# listed. A closed enum's other members are open to every object (`.*`), since each of its values is a literal.
# Metadata, conformances and copies are not members, so any object may carry a value. A
# type in LOGGABLE_TYPES and not here is a closed set whose every value's text is a literal, so any member of it may
# be called.
EVERY = frozenset({"*"})
CORE = "PayabliSDKCore/"
TAP = "PayabliSDKTapToPay/"
TYPE_RULES = {
    "PayabliSDKCore.RouteTemplate": ((r"init\(stringLiteral: Swift\.StaticString\) -> PayabliSDKCore\.RouteTemplate",
                                      EVERY), (r"path\.getter : Swift\.String", EVERY)),
    "PayabliSDKCore.ErrorDomain": ((r"init\(of: Swift\.Error\) -> PayabliSDKCore\.ErrorDomain",
                                    frozenset({TAP + "ErrorSummary.o", TAP + "AppAttestService+Requests.o",
                                               CORE + "PayabliService.o"})), (r".*", EVERY)),
    "PayabliSDKCore.ResponseCode": (),
    "PayabliSDKTapToPay.TransactionId": (),
    "PayabliSDKTapToPay.CardNetwork": ((r"init\(parsing: Swift\.String\?\) -> PayabliSDKTapToPay\.CardNetwork",
                                        frozenset({TAP + "FiservCardReader.o"})), (r".*", EVERY)),
    "PayabliSDKTapToPay.ReaderTransactionState": ((r"init\(parsing: Swift\.String\?\) -> "
                                                   r"PayabliSDKTapToPay\.ReaderTransactionState",
                                                   frozenset({TAP + "FiservCardReader.o"})), (r".*", EVERY)),
    "PayabliSDKTapToPay.CustomerFieldPresence": (
        (r"init\(field: PayabliSDKTapToPay\.LoggedCustomerField, isSet: Swift\.Bool\) -> "
         r"PayabliSDKTapToPay\.CustomerFieldPresence", frozenset({TAP + "PayabliTTP+Charge.o"})),),
    # A response the service did not send could carry a code into a decline, so only the transport builds one with a
    # body. The pay-in error builds one through the initializer that takes none.
    "PayabliSDKCore.PayabliResponse": (
        (r"init\(statusCode: Swift\.Int, headers: \[Swift\.String : Swift\.String\], body: Foundation\.Data\) -> "
         r"PayabliSDKCore\.PayabliResponse", frozenset({CORE + "PayabliService.o"})),
        (r"withoutBody\(statusCode: Swift\.Int\) -> PayabliSDKCore\.PayabliResponse",
         frozenset({"PayabliSDKPayIn/PayabliPayInError.o"})),
        (r"(?:statusCode|headers|body|isSuccessful|description)\.getter : [\w.\[\] :]+", EVERY),
        (r"header\(Swift\.String\) -> Swift\.String\?", EVERY)),
}
# The types that hold a value read from the service's answer, with the objects that may decode each: the files that
# decode the service's answers. Each type that stores one of these is listed too, so JSON an object builds cannot reach
# the value through it.
DECODER_RULES = {
    "PayabliSDKCore.ResponseCode": frozenset({CORE + "PayabliService.o", CORE + "ResponseEnvelope.o"}),
    "PayabliSDKCore.PayabliV2Envelope": frozenset({CORE + "PayabliV2Decoding.o", TAP + "TTPTransactionClient.o"}),
    "PayabliSDKCore.PayabliDeclineError": frozenset({CORE + "PayabliService.o"}),
    "PayabliSDKTapToPay.TransactionId": frozenset({TAP + "TTPTransactionWireFormat.o"}),
    "PayabliSDKTapToPay.InitiateData": frozenset({TAP + "TTPTransactionClient.o"}),
}
DECODES = {name: re.compile(rf"(?<![\w.]){re.escape(name)}(?:<[^>]*>)?"
                            r"(?: : Swift\.Decodable\b|\.init\(from: Swift\.Decoder\))")
           for name in DECODER_RULES}
# Every type that may conform to PayabliLoggable. The cross-capability tests build every value of each.
LOGGABLE_TYPES = frozenset({
    "PayabliSDKCore.PayabliErrorType", "PayabliSDKCore.PayabliLogger.Category", "PayabliSDKCore.LoggedCurrency",
    "PayabliSDKCore.HTTPMethod", "PayabliSDKCore.ErrorDomain", "PayabliSDKCore.ResponseCode",
    "PayabliSDKCore.RouteTemplate", "PayabliSDKCore.SdkState", "PayabliSDKTapToPay.PayabliTTPSessionState",
    "PayabliSDKTapToPay.CardNetwork", "PayabliSDKTapToPay.DeviceRoute", "PayabliSDKTapToPay.TransactionId",
    "PayabliSDKTapToPay.LoggedCustomerField", "PayabliSDKTapToPay.ReaderCredentialKey",
    "PayabliSDKTapToPay.CustomerFieldPresence", "PayabliSDKTapToPay.ReaderTransactionState",
})
CONFORMANCE = re.compile(r"protocol conformance descriptor for (?P<type>.+) : PayabliSDKCore\.PayabliLoggable in \w+")
# A loggable type's own mirror could show the storage tests less than the type stores, so none may bring one. A leaf
# mirror's conformance defines this one too.
OWN_MIRROR = re.compile(r"protocol conformance descriptor for (?P<type>.+) : Swift\.CustomReflectable in \w+")
# The message or its interpolation type, wherever a symbol names it.
MESSAGE_NAME = re.compile(r"(?<![\w.])PayabliSDKCore\.PayabliLogMessage(?![\w])")
# The types a vocabulary file may name only in a spelling VOCABULARY_DEFINITIONS lists, with why. Any other symbol
# naming one (a factory, an `inout` or `mutating` member, a property, a closure) could make a value from text.
PINNED = {
    "PayabliSDKCore.RouteTemplate": "A route is made only by its literal initializer",
    "PayabliSDKCore.ResponseCode": "A response code is made only by decoding the service's answer",
    "PayabliSDKTapToPay.TransactionId": "A transaction id is made only by decoding the service's answer",
    "PayabliSDKCore.PayabliResponse": "A response is made only by the transport",
}
# A defined symbol a vocabulary file's list is read for by its text: one naming an interpolation, the message or its
# interpolation type, or a pinned type.
LISTED_MENTION = re.compile(r"appendInterpolation|" + MESSAGE_NAME.pattern + "|(?<![\\w.])(?:"
                            + "|".join(re.escape(name) for name in PINNED) + r")(?![\w])")
# The kinds of type that hide the type of a value: an existential (`any P`, `Any`, `AnyObject`) or an opaque type.
HIDING_KINDS = frozenset({"ProtocolList", "ProtocolListWithClass", "ProtocolListWithAnyObject", "OpaqueReturnType",
                          "OpaqueType", "ExistentialMetatype", "ConstrainedExistential"})
# The parts of a declaration's tree that are not the type of a value it takes, returns or holds.
NOT_VALUE_KINDS = frozenset({"DependentGenericSignature", "ProtocolConformance"})
# A declaration another module wrote, emitted into this object: the demangled text starts with that module.
FOREIGN = re.compile(r"(?:static )?(?:\(extension in (?!PayabliSDK)\w+\):|(?!PayabliSDK)\w+\.)")
# The kinds that write a variable, or reach its storage, rather than read it.
WRITING_KINDS = frozenset({"Setter", "ModifyAccessor", "Modify2Accessor", "MaterializeForSet", "WillSet", "DidSet",
                           "InitAccessor", "Initializer", "Variable"})
STORAGE_KINDS = frozenset({"UnsafeMutableAddressor", "OwningMutableAddressor", "NativeOwningMutableAddressor",
                           "NativePinningMutableAddressor", "UnsafeAddressor", "OwningAddressor",
                           "NativeOwningAddressor", "NativePinningAddressor", "GlobalVariableOnceFunction"})
# The kinds of symbol, as the demangler's tree names them, that hold no code able to make a value: metadata,
# descriptors, witness tables and their caches, the compiler's copies and destroys of a value, a token a one-time
# initialization sets, and a thunk that only passes a call on to the function it is handed, which is read where it is
# defined. Every other kind is read as code.
NO_VALUE_KINDS = frozenset({
    "AnonymousDescriptor", "AssociatedConformanceDescriptor", "AssociatedTypeDescriptor",
    "AssociatedTypeMetadataAccessor", "AssociatedTypeWitnessTableAccessor", "BaseConformanceDescriptor",
    "BaseWitnessTableAccessor", "CanonicalSpecializedGenericTypeMetadataAccessFunction", "ClassMetadataBaseOffset",
    "DefaultAssociatedConformanceAccessor", "ExtensionDescriptor", "FieldOffset", "FullTypeMetadata",
    "GenericProtocolWitnessTable", "GenericProtocolWitnessTableInstantiationFunction", "GenericTypeMetadataPattern",
    "GlobalVariableOnceToken", "LazyProtocolWitnessTableAccessor", "LazyProtocolWitnessTableCacheVariable",
    "MetadataInstantiationCache", "MethodDescriptor", "ModuleDescriptor", "NominalTypeDescriptor",
    "NominalTypeDescriptorRecord", "OpaqueTypeDescriptor", "OpaqueTypeDescriptorAccessor",
    "OpaqueTypeDescriptorAccessorImpl", "OpaqueTypeDescriptorAccessorKey", "OpaqueTypeDescriptorAccessorVar",
    "OpaqueTypeDescriptorRecord", "OutlinedAssignWithCopy",
    "OutlinedAssignWithCopyNoValueWitness", "OutlinedAssignWithTake", "OutlinedAssignWithTakeNoValueWitness",
    "OutlinedConsume", "OutlinedCopy", "OutlinedDestroy", "OutlinedDestroyNoValueWitness",
    "OutlinedInitializeWithCopy", "OutlinedInitializeWithCopyNoValueWitness", "OutlinedInitializeWithTake",
    "OutlinedInitializeWithTakeNoValueWitness", "OutlinedRelease", "OutlinedRetain", "PropertyDescriptor",
    "ProtocolConformanceDescriptor", "ProtocolConformanceDescriptorRecord", "ProtocolDescriptor",
    "ProtocolDescriptorRecord", "ProtocolRequirementsBaseDescriptor", "ProtocolWitnessTable",
    "ProtocolWitnessTablePattern", "ReabstractionThunk", "ReabstractionThunkHelper",
    "ReabstractionThunkHelperWithGlobalActor", "ReabstractionThunkHelperWithSelf",
    "ReflectionMetadataAssocTypeDescriptor", "ReflectionMetadataBuiltinDescriptor",
    "ReflectionMetadataFieldDescriptor", "ReflectionMetadataSuperclassDescriptor", "ResilientProtocolWitnessTable",
    "TypeMetadata", "TypeMetadataAccessFunction", "TypeMetadataCompletionFunction", "TypeMetadataDemanglingCache",
    "TypeMetadataInstantiationCache", "TypeMetadataInstantiationFunction", "TypeMetadataLazyCache",
    "TypeMetadataMangledNameRef", "TypeMetadataSingletonInitializationCache", "ValueWitness", "ValueWitnessTable",
})
# The kinds that are code written inside another declaration, read as that declaration: a closure, a forwarder that
# applies a function, and a default argument's value. A local function is one too, found by its `LocalDeclName`.
INSIDE_KINDS = frozenset({"ExplicitClosure", "ImplicitClosure", "PartialApplyForwarder", "DefaultArgumentInitializer"})
# What the demangler writes before the declaration a forwarder or a default argument belongs to.
INSIDE_PREFIX = re.compile(r"partial apply forwarder for |default argument \d+ of ")
# What the demangler writes before a function a symbol is a form of: a merged copy, an `@objc` or `@nonobjc` thunk,
# an async function pointer, a partial function of an async function, a `super` or `dynamic` reference, and a
# back deployment thunk or fallback.
MARKER_PREFIX = re.compile(r"merged |@objc |@nonobjc |async function pointer to |\(\d+\) (?:await|suspend) resume "
                           r"partial function for |super |dynamic |back deployment (?:thunk|fallback) for ")
# The start of a closure's or a local function's text: its name and number, then its type and ` in `.
LOCAL_NAME = re.compile(r"(?:implicit closure|closure|[^\s#]+) #\d+ ")
# A private name's file discriminator, dropped before a symbol is compared with the list.
DISCRIMINATOR = re.compile(r"\((?P<name>\w+) in _[0-9A-F]{32}\)")
# The one initializer each pinned value type is made by: a route by its literal, a value from the service by decoding
# the service's answer.
MADE_BY = frozenset({
    "PayabliSDKCore.RouteTemplate.init(stringLiteral: Swift.StaticString) -> PayabliSDKCore.RouteTemplate",
    "PayabliSDKCore.ResponseCode.init(from: Swift.Decoder) throws -> PayabliSDKCore.ResponseCode",
    "PayabliSDKTapToPay.TransactionId.init(from: Swift.Decoder) throws -> PayabliSDKTapToPay.TransactionId",
})
# In a vocabulary file, the one stored property outside the pinned types that keeps a pinned value: the decoded code a
# decline carries. Its getter returns what was stored.
HELD = frozenset({
    "PayabliSDKCore.PayabliDeclineError.loggedCode.getter : PayabliSDKCore.ResponseCode?",
})
# Every other symbol the vocabulary files define that `unlisted_definition` reads, with private discriminators
# dropped: the values' and the message's own accessors, descriptions, comparisons, conformance witnesses and private
# helpers, the errors' decoders and the initializers and witnesses that take or return an error, the decline's
# initializers that take a decoded code, the static constants (the errors' default reasons and the message's card
# number length), and the closure an array's interpolation writes each value with.
DEFINED = frozenset({
    "PayabliSDKCore.ErrorDomain.init(of: Swift.Error) -> PayabliSDKCore.ErrorDomain",
    "implicit closure #1 (A) -> Swift.String in PayabliSDKCore.PayabliLogMessage.StringInterpolation."
    "appendInterpolation<A where A: PayabliSDKCore.PayabliLoggable>([A]) -> ()",
    "partial apply forwarder for implicit closure #1 (A) -> Swift.String in PayabliSDKCore.PayabliLogMessage."
    "StringInterpolation.appendInterpolation<A where A: PayabliSDKCore.PayabliLoggable>([A]) -> ()",
    "PayabliSDKCore.PayabliDeclineError.carrying(httpStatus: Swift.Int?, rawCode: Swift.String?, loggedCode: "
    "PayabliSDKCore.ResponseCode?) -> PayabliSDKCore.PayabliDeclineError",
    "PayabliSDKCore.PayabliDeclineError.defaultReason.unsafeMutableAddressor : Swift.String",
    "PayabliSDKCore.PayabliDeclineError.init(copying: PayabliSDKCore.PayabliDeclineError, httpStatus: Swift.Int?, "
    "rawCode: Swift.String?, loggedCode: PayabliSDKCore.ResponseCode?) -> PayabliSDKCore.PayabliDeclineError",
    "PayabliSDKCore.PayabliDeclineError.init(from: Swift.Decoder) throws -> PayabliSDKCore.PayabliDeclineError",
    "PayabliSDKCore.PayabliFieldError.init(from: Swift.Decoder) throws -> PayabliSDKCore.PayabliFieldError",
    "PayabliSDKCore.PayabliGenericError.init(type: PayabliSDKCore.PayabliErrorType, reason: Swift.String, detail: "
    "Swift.String?, underlying: Swift.Error?) -> PayabliSDKCore.PayabliGenericError",
    "PayabliSDKCore.PayabliGenericError.init(type: PayabliSDKCore.PayabliErrorType, reason: Swift.String, detail: "
    "Swift.String?, underlying: Swift.Error?, httpStatus: Swift.Int?, rawCode: Swift.String?) -> "
    "PayabliSDKCore.PayabliGenericError",
    "PayabliSDKCore.PayabliGenericError.underlying.getter : Swift.Error?",
    "PayabliSDKCore.PayabliLogMessage.(cardNumberLength in _).unsafeMutableAddressor : Swift.Int",
    "PayabliSDKCore.PayabliLogMessage.(unchecked in _).getter : Swift.String",
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation.(unchecked in _).getter : Swift.String",
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation.(unchecked in _).setter : Swift.String",
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation.appendLiteral(Swift.StaticString) -> ()",
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation.init(literalCapacity: Swift.Int, interpolationCount: "
    "Swift.Int) -> PayabliSDKCore.PayabliLogMessage.StringInterpolation",
    "PayabliSDKCore.PayabliLogMessage.customMirror.getter : Swift.Mirror",
    "PayabliSDKCore.PayabliLogMessage.debugDescription.getter : Swift.String",
    "PayabliSDKCore.PayabliLogMessage.description.getter : Swift.String",
    "PayabliSDKCore.PayabliLogMessage.init(stringInterpolation: "
    "PayabliSDKCore.PayabliLogMessage.StringInterpolation) -> PayabliSDKCore.PayabliLogMessage",
    "PayabliSDKCore.PayabliLogMessage.init(stringLiteral: Swift.StaticString) -> PayabliSDKCore.PayabliLogMessage",
    "PayabliSDKCore.PayabliLogMessage.init(unchecked: Swift.String) -> PayabliSDKCore.PayabliLogMessage",
    "PayabliSDKCore.PayabliLogMessage.rendered.getter : Swift.String",
    "PayabliSDKCore.PayabliPaymentError.asPayabliError.getter : PayabliSDKCore.PayabliError",
    "PayabliSDKCore.PayabliServerError.defaultReason.unsafeMutableAddressor : Swift.String",
    "PayabliSDKCore.PayabliServerError.init(from: Swift.Decoder) throws -> PayabliSDKCore.PayabliServerError",
    "PayabliSDKCore.PayabliValidationError.defaultReason.unsafeMutableAddressor : Swift.String",
    "PayabliSDKCore.PayabliValidationError.init(from: Swift.Decoder) throws -> "
    "PayabliSDKCore.PayabliValidationError",
    "PayabliSDKCore.ResponseCode.(Parts in _).digits.getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.(Parts in _).init(letter: Swift.Int, digits: Swift.Int, width: Swift.Int) -> "
    "PayabliSDKCore.ResponseCode.(Parts in _)",
    "PayabliSDKCore.ResponseCode.(Parts in _).letter.getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.(Parts in _).width.getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.(digits in _).getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.(letter in _).getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.(width in _).getter : Swift.Int",
    "PayabliSDKCore.ResponseCode.logDescription.getter : Swift.String",
    "PayabliSDKCore.RouteTemplate.(literal in _).getter : Swift.StaticString",
    "PayabliSDKCore.RouteTemplate.logDescription.getter : Swift.String",
    "PayabliSDKCore.RouteTemplate.path.getter : Swift.String",
    "PayabliSDKTapToPay.TransactionId.(Parts in _).high.getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(Parts in _).init(paypoint: Swift.Int, width: Swift.Int, high: Swift.Int, low: "
    "Swift.Int) -> PayabliSDKTapToPay.TransactionId.(Parts in _)",
    "PayabliSDKTapToPay.TransactionId.(Parts in _).low.getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(Parts in _).paypoint.getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(Parts in _).width.getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(high in _).getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(low in _).getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(paypoint in _).getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.(width in _).getter : Swift.Int",
    "PayabliSDKTapToPay.TransactionId.logDescription.getter : Swift.String",
    "key path getter for PayabliSDKCore.PayabliLoggable.logDescription : Swift.String : <A where A: "
    "PayabliSDKCore.PayabliLoggable>A",
    "one-time initialization function for (cardNumberLength in _)",
    "one-time initialization function for defaultReason",
    "protocol witness for PayabliSDKCore.PayabliLoggable.logDescription.getter : Swift.String in conformance "
    "PayabliSDKCore.ResponseCode : PayabliSDKCore.PayabliLoggable in PayabliSDKCore",
    "protocol witness for PayabliSDKCore.PayabliLoggable.logDescription.getter : Swift.String in conformance "
    "PayabliSDKCore.RouteTemplate : PayabliSDKCore.PayabliLoggable in PayabliSDKCore",
    "protocol witness for PayabliSDKCore.PayabliLoggable.logDescription.getter : Swift.String in conformance "
    "PayabliSDKTapToPay.TransactionId : PayabliSDKCore.PayabliLoggable in PayabliSDKTapToPay",
    "protocol witness for Swift.CustomDebugStringConvertible.debugDescription.getter : Swift.String in conformance "
    "PayabliSDKCore.PayabliLogMessage : Swift.CustomDebugStringConvertible in PayabliSDKCore",
    "protocol witness for Swift.CustomReflectable.customMirror.getter : Swift.Mirror in conformance "
    "PayabliSDKCore.PayabliLogMessage : Swift.CustomReflectable in PayabliSDKCore",
    "protocol witness for Swift.CustomStringConvertible.description.getter : Swift.String in conformance "
    "PayabliSDKCore.PayabliLogMessage : Swift.CustomStringConvertible in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKCore.PayabliDeclineError : Swift.Decodable in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKCore.PayabliFieldError : Swift.Decodable in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKCore.PayabliServerError : Swift.Decodable in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKCore.PayabliValidationError : Swift.Decodable in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKCore.ResponseCode : Swift.Decodable in PayabliSDKCore",
    "protocol witness for Swift.Decodable.init(from: Swift.Decoder) throws -> A in conformance "
    "PayabliSDKTapToPay.TransactionId : Swift.Decodable in PayabliSDKTapToPay",
    "protocol witness for Swift.Error._getEmbeddedNSError() -> Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliDeclineError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._getEmbeddedNSError() -> Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliGenericError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._getEmbeddedNSError() -> Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliPaymentError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._getEmbeddedNSError() -> Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliServerError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._getEmbeddedNSError() -> Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliValidationError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._userInfo.getter : Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliDeclineError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._userInfo.getter : Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliGenericError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._userInfo.getter : Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliPaymentError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._userInfo.getter : Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliServerError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.Error._userInfo.getter : Swift.AnyObject? in conformance "
    "PayabliSDKCore.PayabliValidationError : Swift.Error in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByExtendedGraphemeClusterLiteral.init(extendedGraphemeClusterLiteral: "
    "A.ExtendedGraphemeClusterLiteralType) -> A in conformance PayabliSDKCore.PayabliLogMessage : "
    "Swift.ExpressibleByExtendedGraphemeClusterLiteral in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByExtendedGraphemeClusterLiteral.init(extendedGraphemeClusterLiteral: "
    "A.ExtendedGraphemeClusterLiteralType) -> A in conformance PayabliSDKCore.RouteTemplate : "
    "Swift.ExpressibleByExtendedGraphemeClusterLiteral in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByStringInterpolation.init(stringInterpolation: A.StringInterpolation) "
    "-> A in conformance PayabliSDKCore.PayabliLogMessage : Swift.ExpressibleByStringInterpolation in "
    "PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByStringLiteral.init(stringLiteral: A.StringLiteralType) -> A in "
    "conformance PayabliSDKCore.PayabliLogMessage : Swift.ExpressibleByStringLiteral in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByStringLiteral.init(stringLiteral: A.StringLiteralType) -> A in "
    "conformance PayabliSDKCore.RouteTemplate : Swift.ExpressibleByStringLiteral in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByUnicodeScalarLiteral.init(unicodeScalarLiteral: "
    "A.UnicodeScalarLiteralType) -> A in conformance PayabliSDKCore.PayabliLogMessage : "
    "Swift.ExpressibleByUnicodeScalarLiteral in PayabliSDKCore",
    "protocol witness for Swift.ExpressibleByUnicodeScalarLiteral.init(unicodeScalarLiteral: "
    "A.UnicodeScalarLiteralType) -> A in conformance PayabliSDKCore.RouteTemplate : "
    "Swift.ExpressibleByUnicodeScalarLiteral in PayabliSDKCore",
    "protocol witness for Swift.StringInterpolationProtocol.appendLiteral(A.StringLiteralType) -> () in "
    "conformance PayabliSDKCore.PayabliLogMessage.StringInterpolation : Swift.StringInterpolationProtocol in "
    "PayabliSDKCore",
    "protocol witness for Swift.StringInterpolationProtocol.init(literalCapacity: Swift.Int, interpolationCount: "
    "Swift.Int) -> A in conformance PayabliSDKCore.PayabliLogMessage.StringInterpolation : "
    "Swift.StringInterpolationProtocol in PayabliSDKCore",
    "protocol witness for static Swift.Equatable.== infix(A, A) -> Swift.Bool in conformance "
    "PayabliSDKCore.PayabliLogMessage : Swift.Equatable in PayabliSDKCore",
    "protocol witness for static Swift.Equatable.== infix(A, A) -> Swift.Bool in conformance "
    "PayabliSDKCore.ResponseCode : Swift.Equatable in PayabliSDKCore",
    "protocol witness for static Swift.Equatable.== infix(A, A) -> Swift.Bool in conformance "
    "PayabliSDKCore.RouteTemplate : Swift.Equatable in PayabliSDKCore",
    "protocol witness for static Swift.Equatable.== infix(A, A) -> Swift.Bool in conformance "
    "PayabliSDKTapToPay.TransactionId : Swift.Equatable in PayabliSDKTapToPay",
    "static PayabliSDKCore.PayabliDeclineError.defaultReason : Swift.String",
    "static PayabliSDKCore.PayabliLogMessage.(cardNumberLength in _) : Swift.Int",
    "static PayabliSDKCore.PayabliLogMessage.(cardNumberLength in _).getter : Swift.Int",
    "static PayabliSDKCore.PayabliLogMessage.(isASCIILetter in _)(Swift.Unicode.Scalar) -> Swift.Bool",
    "static PayabliSDKCore.PayabliLogMessage.(longDigitRuns in _)(in: Swift.String) -> "
    "[Swift.ClosedRange<Swift.Int>]",
    "static PayabliSDKCore.PayabliLogMessage.(longDigitRunsRedacted in _)(Swift.String) -> Swift.String",
    "static PayabliSDKCore.PayabliLogMessage.+ infix(PayabliSDKCore.PayabliLogMessage, "
    "PayabliSDKCore.PayabliLogMessage) -> PayabliSDKCore.PayabliLogMessage",
    "static PayabliSDKCore.PayabliLogMessage.== infix(PayabliSDKCore.PayabliLogMessage, "
    "PayabliSDKCore.PayabliLogMessage) -> Swift.Bool",
    "static PayabliSDKCore.PayabliServerError.defaultReason : Swift.String",
    "static PayabliSDKCore.PayabliValidationError.defaultReason : Swift.String",
    "static PayabliSDKCore.ResponseCode.(parts in _)(of: Swift.String) -> PayabliSDKCore.ResponseCode.(Parts in _)",
    "static PayabliSDKCore.ResponseCode.__derived_struct_equals(PayabliSDKCore.ResponseCode, "
    "PayabliSDKCore.ResponseCode) -> Swift.Bool",
    "static PayabliSDKCore.RouteTemplate.== infix(PayabliSDKCore.RouteTemplate, PayabliSDKCore.RouteTemplate) -> "
    "Swift.Bool",
    "static PayabliSDKTapToPay.TransactionId.(hexHalves in _)(of: [Swift.UInt8]) -> (high: Swift.UInt64, low: "
    "Swift.UInt64)?",
    "static PayabliSDKTapToPay.TransactionId.(parts in _)(of: Swift.String) -> "
    "PayabliSDKTapToPay.TransactionId.(Parts in _)",
    "static PayabliSDKTapToPay.TransactionId.__derived_struct_equals(PayabliSDKTapToPay.TransactionId, "
    "PayabliSDKTapToPay.TransactionId) -> Swift.Bool",
    "variable initialization expression of PayabliSDKCore.PayabliLogMessage.StringInterpolation.(unchecked in _) : "
    "Swift.String",
})
VOCABULARY_DEFINITIONS = LISTED_INTERPOLATIONS | MADE_BY | HELD | DEFINED


def run(command: list[str], stdin: str = "") -> str:
    """Run `command` and return what it printed, failing the check when it fails.

    - Parameter command: the program and its arguments.
    - Parameter stdin: text for its standard input.
    - Returns: its standard output.
    """
    result = subprocess.run(command, input=stdin, capture_output=True, text=True, check=False, timeout=300)
    if result.returncode:
        raise SystemExit(f"error: {' '.join(command[:3])} exited {result.returncode}\n{result.stderr.strip()}")
    return result.stdout


def symbols(objects: list[Path], flags: list[str]) -> dict[Path, list[tuple[str, str]]]:
    """List each object's symbols, raw and demangled.

    - Parameter objects: the object files.
    - Parameter flags: `nm` flags choosing which symbols.
    - Returns: each object's symbols, as pairs of the raw name and the demangled one.
    """
    listed: dict[Path, list[str]] = {path: [] for path in objects}
    for line in run(["xcrun", "nm", "-A", "-j", *flags, *map(str, objects)]).splitlines():
        path, _, symbol = line.partition(": ")
        if path and symbol:
            listed[Path(path)].append(symbol)
    names = demangle([symbol for path in objects for symbol in listed[path]])
    return {path: [(symbol, names[symbol]) for symbol in listed[path]] for path in objects}


def demangle(raw: list[str]) -> dict[str, str]:
    """Demangle symbols, failing the check when the demangler does not answer one line for each.

    - Parameter raw: raw symbols.
    - Returns: each symbol's demangled name.
    """
    unique = sorted(set(raw))
    if not unique:
        return {}
    demangled = run(["xcrun", "swift-demangle", "--compact"], "\n".join(unique) + "\n").splitlines()
    if len(demangled) != len(unique):
        raise SystemExit(f"error: the demangler returned {len(demangled)} names for {len(unique)} symbols")
    return dict(zip(unique, demangled))


def manifest_problems(root: Path) -> list[str]:
    """Read the package manifest as SwiftPM evaluates it, and name what brings in code the object check does not read.

    The source rules read the manifest's text, which a comment, a raw string or a function value can disguise; SwiftPM's
    own reading cannot be disguised. It evaluates the manifest this toolchain selects, so the text rules stay for the
    others and for branches it does not take.

    - Parameter root: the repository root.
    - Returns: one error line per dependency, target that is not source or tests, plugin use and unsafe flag; empty
      when the root has no manifest, since nothing then builds.
    """
    if not (root / "Package.swift").is_file():
        return []
    cache_folder = os.environ.get("CHECK_LOG_SYMBOLS_MANIFEST_CACHE")
    key = hashlib.sha256((root / "Package.swift").read_bytes()).hexdigest()
    cached = Path(cache_folder) / f"{key}.json" if cache_folder else None
    if cached and cached.is_file():
        printed = cached.read_text(encoding="utf-8")
    else:
        with tempfile.TemporaryDirectory() as scratch:
            try:
                result = subprocess.run(["xcrun", "swift", "package", "dump-package", "--package-path", str(root),
                                         "--scratch-path", scratch], capture_output=True, text=True, check=False,
                                        timeout=300)
            except subprocess.TimeoutExpired:
                return ["Package.swift: error: SwiftPM did not read it within 300 seconds"]
        if result.returncode:
            reason = (result.stderr.strip().splitlines() or ["no output"])[-1]
            return [f"Package.swift: error: SwiftPM could not read it ({reason}), so what it builds is unknown"]
        printed = result.stdout
        if cached:
            cached.write_text(printed, encoding="utf-8")
    package = json.loads(printed)
    problems = [f"Package.swift: error: depends on another package, whose code the check does not read"
                for _ in package.get("dependencies", [])]
    for target in package.get("targets", []):
        name, kind = target.get("name"), target.get("type")
        if kind not in ("regular", "test"):
            problems.append(f"Package.swift: error: declares the {kind} target {name}, which the check does not read")
        if target.get("pluginUsages"):
            problems.append(f"Package.swift: error: {name} uses a build plugin, which writes code the check does not "
                            "read")
        if kind != "test" and name.endswith("Tests"):
            problems.append(f"Package.swift: error: {name} is named like a test bundle, whose objects the check skips")
        if not target.get("path"):
            # SwiftPM picks the folder of a target with no path among several, a link among them included.
            problems.append(f"Package.swift: error: {name} names no path, so which folder it compiles is SwiftPM's "
                            "choice; name one")
        # Resolved first, so `Sources/../Other` or a link under `Sources/` is read where it leads.
        place = (root / target["path"]).resolve() if target.get("path") else None
        folders = TARGET_FOLDERS.get(kind, ())
        if place and not any(place.is_relative_to((root / folder).resolve()) for folder in folders):
            problems.append(f"Package.swift: error: {name} is compiled from {target['path']}, outside "
                            f"{', '.join(folders) or 'any folder'}")
        if '"unsafeFlags"' in json.dumps(target.get("settings", [])):
            problems.append(f"Package.swift: error: {name} passes unsafe compiler flags, which the check does not see")
    return problems


def compiled_source_problems(folders: dict[str, Path], root: Path, read: set[str]) -> list[str]:
    """Return why the Swift a build compiled is not what the source rules read and the pins cover.

    - Parameter folders: each shipped target's objects folder, by `<configuration> <target>`.
    - Parameter root: the repository root.
    - Parameter read: the real path of every file the source rules read.
    - Returns: one error line for each folder without one readable output file map, each source it compiled that is
      neither in `read` nor one of the target's own GENERATED sources, and each pinned object compiled from another
      file, a path being compared once its links, `..` and doubled slashes are resolved.
    """
    pinned = {SINK: SINK_SOURCE, MESSAGE_OBJECT: MESSAGE_SOURCE}
    problems = []
    for label, folder in sorted(folders.items()):
        maps = sorted(folder.glob(OUTPUT_FILE_MAP))
        try:
            entries = json.loads(maps[0].read_text(encoding="utf-8")) if len(maps) == 1 else None
        except (OSError, ValueError):
            entries = None
        if not isinstance(entries, dict):
            problems.append(f"error: {label} has no one readable output file map beside its objects, so which source "
                            "each object is compiled from is unknown")
            continue
        generated = os.path.realpath(folder.parents[1] / "DerivedSources")
        compiled: dict[str, str] = {}
        for source, outputs in entries.items():
            if not source:
                continue
            real = os.path.realpath(source) if os.path.isabs(source) else source
            if real not in read and not (os.path.dirname(real) == generated and os.path.basename(real) in GENERATED):
                problems.append(f"error: {label} compiles {source}, which is not a Swift file under "
                                f"{', '.join(SOURCE_FOLDERS)} that the source rules read")
            if isinstance(outputs, dict) and isinstance(outputs.get("object"), str):
                compiled[Path(outputs["object"]).name] = real
        for name, relative in pinned.items():
            target, object_name = name.split("/")
            if label.split()[1] == target and compiled.get(object_name) != os.path.realpath(root / relative):
                problems.append(f"{relative}: error: {label} compiles {object_name} from "
                                f"{compiled.get(object_name, 'no source its output file map names')}, not from this "
                                "file, which this check pins")
    return problems


def clear_formats(path: Path) -> list[str] | None:
    """Read the unified-log formats a compiled object holds, and name each one that does not mark every value private.

    The compiler folds a `Logger` call's message, privacy included, into a format in the object's `__oslogstring`
    section, so this reads what the build writes rather than the source.

    - Parameter path: the object.
    - Returns: each format with a conversion whose privacy is not `private`, or nil when the object holds no format.
    """
    printed = run(["xcrun", "otool", "-v", "-s", "__TEXT", "__oslogstring", str(path)])
    formats = [line.split(None, 1)[1] if len(line.split(None, 1)) > 1 else ""
               for line in printed.splitlines()[2:] if re.match(r"[0-9a-f]+\s", line)]
    if not formats:
        return None
    clear = []
    for text in formats:
        for match in CONVERSION.finditer(text.replace("%%", "")):
            privacy = {part.strip() for part in (match["privacy"] or "").split(",")}
            if "private" not in privacy:
                clear.append(text)
                break
    return clear


def without_comments(text: str) -> str:
    """Blank every comment in Swift source, keeping line breaks and string literals.

    - Parameter text: the source.
    - Returns: the source with each comment's characters but its line breaks replaced by spaces, so a rule that reads
      the text whole is not split by a comment and still reports the right line.
    """
    out: list[str] = []
    index, depth, quote = 0, 0, ""
    while index < len(text):
        two, char = text[index:index + 2], text[index]
        if depth:
            if two == "/*":
                depth, step = depth + 1, 2
            elif two == "*/":
                depth, step = depth - 1, 2
            else:
                step = 1
            out.append("".join("\n" if c == "\n" else " " for c in text[index:index + step]))
        elif quote:
            step = 2 if char == "\\" else len(quote) if text.startswith(quote, index) else 1
            # A one-line string ends at its line break, so a quote this does not model (a raw string's backslash, a
            # regex literal) costs one line, not the rest of the file.
            quote = "" if (text.startswith(quote, index) and char != "\\") or (quote == '"' and char == "\n") else quote
            out.append(text[index:index + step])
        elif two == "//":
            end = text.find("\n", index)
            step = (len(text) if end < 0 else end) - index
            out.append(" " * step)
        elif two == "/*":
            depth, step = 1, 2
            out.append("  ")
        elif char == '"':
            quote = '"""' if text.startswith('"""', index) else '"'
            step = len(quote)
            out.append(quote)
        else:
            step = 1
            out.append(char)
        index += step
    return "".join(out)


def selectors(objects: list[Path]) -> dict[Path, list[str]]:
    """List the selectors each object references, from its `__objc_selrefs` section.

    - Parameter objects: the object files.
    - Returns: each object's selectors.
    """
    files = {str(path): path for path in objects}
    found: dict[Path, list[str]] = {path: [] for path in objects}
    current = None
    for line in run(["xcrun", "otool", "-V", "-s", "__DATA", "__objc_selrefs", *files]).splitlines():
        if line.endswith(":") and line[:-1] in files:
            current = files[line[:-1]]
        elif current and (match := re.search(r"L_selector_data\((.+)\)$", line)):
            found[current].append(match[1])
    return found


def modules(raw: list[str]) -> dict[str, set[str]]:
    """Return the modules each Swift symbol names, from the demangler's tree. A structural type such as `Any` or `()`
    names none.

    - Parameter raw: raw symbols.
    - Returns: for each Swift symbol, every module its tree names.
    """
    swift = sorted({symbol for symbol in raw if symbol.startswith(("_$s", "$s"))})
    named: dict[str, set[str]] = {}
    parsed: set[str] = set()
    current = ""
    for line in run(["xcrun", "swift-demangle", "--tree-only"], "\n".join(swift) + "\n").splitlines():
        if line.startswith("Demangling for "):
            current = line.removeprefix("Demangling for ")
            named[current] = set()
        elif line == "kind=Global":
            parsed.add(current)
        elif match := re.search(r'kind=(?:Module|BuiltinTypeName), text="([^".]*)', line):
            named.setdefault(current, set()).add(match[1])
    missing = [symbol for symbol in swift if symbol not in parsed]
    if missing:
        raise SystemExit(f"error: the demangler could not read {missing[0]} and {len(missing) - 1} more")
    return named


def c_name(symbol: str) -> str | None:
    """Return the C name of a symbol that is not Swift's, without its Mach-O underscore and Darwin variant.

    - Parameter symbol: a raw symbol.
    - Returns: the name, or nil for a Swift symbol.
    """
    if symbol.startswith(("_$s", "$s")):
        return None
    return DARWIN_VARIANT.sub("", symbol[1:] if symbol.startswith("_") else symbol)


def unlisted_interpolation(demangled: str) -> bool:
    """Return whether a symbol names an interpolation of the message, in any form, that INTERPOLATIONS does not list.

    - Parameter demangled: the symbol, demangled.
    - Returns: true when it names one and is not one of the listed interpolations, whole.
    """
    return ("appendInterpolation" in demangled and bool(MESSAGE_INTERPOLATION.search(demangled))
            and demangled not in LISTED_INTERPOLATIONS)


def after_local_name(text: str) -> str | None:
    """Return what follows a closure's or a local function's name, number and type: the declaration it is in.

    - Parameter text: the demangled closure or local function.
    - Returns: the enclosing declaration's text, or nil when the text does not have that shape.
    """
    start = LOCAL_NAME.match(text)
    depth = 0
    for index in range(start.end() if start else len(text), len(text)):
        if text[index] in "([<":
            depth += 1
        elif text[index] in ")]" or (text[index] == ">" and text[index - 1] != "-"):
            depth -= 1
        elif depth == 0 and text.startswith(" in ", index):
            return text[index + 4:]
    return None


def enclosing(demangled: str, tree: Node) -> tuple[str, Node | None, list[tuple[str, Node]]]:
    """Return the declaration code inside another declaration is written in: a closure, a local function, a forwarder
    and a default argument's value are each read as the declaration that holds them. Anything they hand another file
    passes through that declaration's own signature, or through storage, which is read itself. A merged copy, a thunk,
    an async function pointer and an async partial function are read as the function after their marker. A symbol of
    any other shape is read as itself.

    - Parameter demangled: a defined symbol, demangled.
    - Parameter tree: its `Global` node.
    - Returns: the declaration's text and node, and the own text and type of each closure and local function passed on
      the way to it. The node is nil for a forwarder that names no function.
    """
    text = demangled
    markers = 0
    while markers < len(tree.children) - 1 and all(child.kind == "Number" for child in tree.children[markers].children):
        prefix = MARKER_PREFIX.match(text)
        text = text[prefix.end():] if prefix else text
        markers += 1
    node = tree.children[markers] if tree.children else None
    inside: list[tuple[str, Node]] = []
    while node is not None:
        if node.kind in INSIDE_KINDS - {"ExplicitClosure", "ImplicitClosure"}:
            prefix = INSIDE_PREFIX.match(text)
            if prefix is None:
                break
            text = text[prefix.end():]
        elif node.kind in INSIDE_KINDS or any(child.kind == "LocalDeclName" for child in node.children):
            rest = after_local_name(text)
            if rest is None:
                break
            inside.append((text[:len(text) - len(rest) - 4], Node(node.kind, node.text, node.children[1:])))
            text = rest
        else:
            break
        node = node.children[0] if node.children else None
    return text, node, inside


def reaches(node: Node, kinds: frozenset[str]) -> bool:
    """Return whether a declaration's type holds a node of one of some kinds.

    - Parameter node: a declaration's node.
    - Parameter kinds: the kinds to find.
    - Returns: whether one is reached outside a generic signature and a conformance.
    """
    return node.kind in kinds or any(reaches(child, kinds) for child in node.children
                                     if child.kind not in NOT_VALUE_KINDS)


def hides_value(node: Node) -> bool:
    """Return whether a value a declaration takes, returns or holds has an existential, an opaque or, outside a
    conformance's witness, a generic type. A parameter counts, because a closure or an `inout` parameter hands a value
    back.

    - Parameter node: a declaration's node.
    - Returns: whether one does.
    """
    return reaches(node, HIDING_KINDS) or (node.kind != "ProtocolWitness"
                                           and reaches(node, frozenset({"DependentGenericParamType"})))


def is_storage(node: Node) -> bool:
    """Return whether a declaration is a static or global variable's storage, or writes it.

    - Parameter node: a declaration's node.
    - Returns: whether it is an addressor, a one-time initialization, a static variable or a write to one, or a
      global variable or a write to one.
    """
    if node.kind in STORAGE_KINDS:
        return True
    if node.kind == "Static":
        return any(child.kind in WRITING_KINDS for child in node.children)
    variable = node if node.kind == "Variable" else next(
        (child for child in node.children if child.kind == "Variable"), None) if node.kind in WRITING_KINDS else None
    return variable is not None and bool(variable.children) and variable.children[0].kind == "Module"


def listed(demangled: str) -> bool:
    """Return whether VOCABULARY_DEFINITIONS lists a symbol, read without a private name's file discriminator.

    - Parameter demangled: the symbol, demangled.
    - Returns: whether the list holds it whole.
    """
    return DISCRIMINATOR.sub(r"(\g<name> in _)", demangled) in VOCABULARY_DEFINITIONS


def unlisted_closure(demangled: str, inside: list[tuple[str, Node]]) -> str | None:
    """Return why a vocabulary file may not define a closure or a local function, read by its own type, when
    VOCABULARY_DEFINITIONS does not list it whole: one whose own type names an interpolation or the message, or takes
    or returns a value of an existential, opaque or generic type. A pinned type in its own type is read through the
    declaration it is in, which is the only place it can hand that value. A closure is never storage: a static or
    global variable it writes is defined, and read, as itself.

    - Parameter demangled: the defined symbol, demangled.
    - Parameter inside: what `enclosing` returned for each closure and local function in it.
    - Returns: the reason, or nil when the symbol is listed or no closure in it is one of those.
    """
    for text, node in inside:
        record = "appendInterpolation" in text or MESSAGE_NAME.search(text)
        if not (record or hides_value(node)):
            continue
        if listed(demangled):
            return None
        if record:
            return "A closure's own type names a log record, which is made only by its literal and its interpolations"
        return "A closure's own existential, opaque or generic type hides the type of a value it takes or returns"
    return None


def unlisted_definition(demangled: str, tree: Node) -> str | None:
    """Return why a vocabulary file may not define a symbol when VOCABULARY_DEFINITIONS does not list it: one naming
    an interpolation, the message, its interpolation type or a pinned type, or, written in the SDK, one taking or
    returning a value of an existential, opaque or generic type, or a static or global variable. Code inside a
    declaration is read as that declaration, and a closure's or a local function's own type is read too.

    - Parameter demangled: the defined symbol, demangled.
    - Parameter tree: its `Global` node.
    - Returns: the reason, or nil when the symbol is listed, is none of them, or holds no code.
    """
    full = demangled
    demangled, node, inside = enclosing(demangled, tree)
    if node is None or node.kind in NO_VALUE_KINDS:
        return None
    own = not FOREIGN.match(demangled)
    if own and (reason := unlisted_closure(full, inside)):
        return reason
    mention, hidden, shared = LISTED_MENTION.search(demangled), own and hides_value(node), own and is_storage(node)
    if not (mention or hidden or shared):
        return None
    if listed(demangled):
        return None
    if "appendInterpolation" in demangled:
        return "An interpolation INTERPOLATIONS in this check does not list"
    for type_name, reason in PINNED.items():
        if re.search(rf"(?<![\w.]){re.escape(type_name)}(?![\w])", demangled):
            return reason
    if mention:
        return "A log record is made only by its literal and the interpolations INTERPOLATIONS lists"
    if hidden:
        return "An existential, opaque or generic type hides the type of a value it takes or returns"
    return "A static or global variable can hold text another file stored in it"


def call_problem(name: str, raw: str, demangled: str, context: Context) -> str | None:
    """Return why one object may not call one symbol.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter raw: the symbol as the object names it.
    - Parameter demangled: the same symbol, demangled.
    - Parameter context: the allowed symbols, the modules of each Swift symbol, and the SDK's own modules.
    - Returns: the refusal, or nil when the call is allowed.
    """
    function = c_name(raw)
    if function is not None and function not in C_ALLOWED:
        if function in C_WRITERS or function.startswith(C_PREFIXES):
            return f"calls {function}, which writes to the log or the console"
        if function in LOOKUPS:
            return f"calls {function}, which finds a function or a class by its name"
    if WRITER.search(demangled):
        return f"calls {demangled}, which writes to the log or the console"
    if SWIFT_LOOKUP.search(demangled) or SELECTOR_LITERAL.search(demangled):
        return f"calls {demangled}, which finds a method or a type by its name"
    if name != SINK and ((function or "").lstrip("_").startswith(UNIFIED_LOG_PREFIXES)
                         or "os" in context.modules.get(raw, set())):
        return (f"calls {demangled}, from the unified log's module. Only {SINK_SOURCE} uses it; log through "
                "PayabliLogger")
    if unlisted_interpolation(demangled):
        return f"calls {demangled}, an interpolation INTERPOLATIONS in this check does not list"
    member = MESSAGE_MEMBER.search(demangled)
    if name not in VOCABULARY and member and member["member"] not in ALLOWED_MEMBERS:
        return f"calls {demangled}. Build a PayabliLogMessage from a literal with interpolation"
    if (name not in VOCABULARY and not member and raw in context.vocabulary and MESSAGE_NAME.search(demangled)
            and context.trees[raw].children and context.trees[raw].children[0].kind not in NO_VALUE_KINDS):
        return f"calls {demangled}, which a vocabulary file defines around a log record"
    if problem := type_problem(name, demangled):
        return problem
    if function is not None and raw not in context.allowed and not ALLOWED_SHAPE.fullmatch(raw):
        return (f"calls {raw}, which {ALLOWED_FILE} does not list. List it once it is shown to write nothing to the "
                "log or the console and to find nothing by its name")
    unknown = sorted(context.modules.get(raw, set()) - MODULES - context.own)
    if unknown:
        return (f"calls {demangled}, from {', '.join(unknown)}. Add a module to MODULES in this check "
                "once it is shown to reach no log or console writer")
    return None


def type_problem(name: str, demangled: str) -> str | None:
    """Return why one object may not call a member of a type in TYPE_RULES, or decode a type in DECODER_RULES.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter demangled: the symbol it refers to, demangled.
    - Returns: the refusal, or nil when the reference is allowed.
    """
    for type_name, rules in TYPE_RULES.items():
        member = re.match(rf"(?:static )?{re.escape(type_name)}\.(?P<member>.*)", demangled)
        if member is None:
            continue
        for pattern, callers in rules:
            if re.fullmatch(pattern, member["member"]):
                if callers is EVERY or name in callers:
                    break
                return f"calls {demangled}, which only {', '.join(sorted(callers))} may call"
        else:
            return f"calls {demangled}, a member of {type_name} that TYPE_RULES in this check does not list"
    for type_name, callers in DECODER_RULES.items():
        if name not in callers and DECODES[type_name].search(demangled):
            return (f"decodes {type_name} through {demangled}. Only {', '.join(sorted(callers))} decode it, from the "
                    "service's answer")
    return None


@dataclass
class Node:
    """One node of the demangler's tree."""

    kind: str
    text: str
    children: list[Node]


def trees(raw: list[str]) -> dict[str, Node]:
    """Return the demangler's tree of each Swift symbol, failing the check when one cannot be read.

    - Parameter raw: raw symbols.
    - Returns: for each Swift symbol, its `Global` node.
    """
    swift = sorted({symbol for symbol in raw if symbol.startswith(("_$s", "$s"))})
    found: dict[str, Node] = {}
    current, path = "", []
    for line in run(["xcrun", "swift-demangle", "--tree-only"], "\n".join(swift) + "\n").splitlines():
        if line.startswith("Demangling for "):
            current, path = line.removeprefix("Demangling for "), []
            continue
        match = TREE_LINE.fullmatch(line)
        if not line.strip() or (match is None and not current):
            continue
        depth = len(match["indent"]) // 2 if match else -1
        if match is None or depth > len(path) or (depth == 0) != (match["kind"] == "Global"):
            raise SystemExit(f"error: the demangler's tree of {current} has a line this check cannot read: {line}")
        node = Node(match["kind"], match["text"] or "", [])
        del path[depth:]
        if path:
            path[-1].children.append(node)
        else:
            found[current] = node
        path.append(node)
    missing = [symbol for symbol in swift if symbol not in found]
    if missing:
        raise SystemExit(f"error: the demangler could not read {missing[0]} and {len(missing) - 1} more")
    return found


def context_names(node: Node, in_signature: bool = False) -> set[str]:
    """Return the names a declaration's context holds: the types and members it is declared in, and the requirements
    of a constrained extension. A declaration's own type, the type a compiler helper such as `outlined copy of` is
    about, and the generic signature of anything but an extension are not its context.

    - Parameter node: a node of the demangler's tree.
    - Parameter in_signature: whether the node is inside an extension's generic signature, whose requirements are
      context.
    - Returns: the text of every `Identifier` reached.
    """
    names = {node.text} if node.kind == "Identifier" else set()
    in_signature = in_signature or node.kind == "DependentGenericSignature"
    for child in node.children:
        if in_signature or child.kind not in ("Type", "LabelList", "DependentGenericSignature") or \
                (child.kind == "DependentGenericSignature" and node.kind == "Extension"):
            names |= context_names(child, in_signature)
    return names


def requirement_names(node: Node) -> set[str]:
    """Return the names the same-type requirements in a tree hold, wherever they are: in an extension's `where`
    clause, or in a member's own, which sits in the member's type.

    - Parameter node: a node of the demangler's tree.
    - Returns: the text of every `Identifier` inside a same-type requirement.
    """
    if node.kind == "DependentGenericSameTypeRequirement":
        return context_names(node, in_signature=True)
    names: set[str] = set()
    for child in node.children:
        names |= requirement_names(child)
    return names


def foreign_references(name: str, undefined: list[tuple[str, str]], owners: dict[str, set[str]],
                       context: Context) -> list[str]:
    """Return what a vocabulary object or the sink refers to that another SDK file defines, past what its declarations
    need: for the message's object and the sink, any other file, vocabulary files included; for the others, any file
    outside the vocabulary.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter undefined: the symbols it refers to and does not define, raw and demangled.
    - Parameter owners: for each symbol a shipped object defines, those objects.
    - Parameter context: the trees of the symbols the SDK defines, and which of them are code.
    - Returns: one refusal for each symbol another file defines, unless it is a descriptor in DESCRIPTOR_KINDS that no
      object defines as code, or a function in SINK_CALLS for the sink and NUMBER_CALLS for the others. A call, a key
      path, a function value, a conformance and a global all name one.
    """
    problems = []
    for raw, demangled in undefined:
        tree = context.trees.get(raw)
        others = owners.get(raw, set()) - ({name} if name in (MESSAGE_OBJECT, SINK) else VOCABULARY)
        if others and demangled not in (SINK_CALLS if name == SINK else NUMBER_CALLS) and not (
                raw not in context.code and tree and tree.children and tree.children[0].kind in DESCRIPTOR_KINDS):
            problems.append(f"{name}: error: refers to {demangled}, which {', '.join(sorted(others))} declares. "
                            "Write what a log record holds in the vocabulary files")
    return problems


def declares_vocabulary(tree: Node | None) -> bool:
    """Return whether a defined symbol declares what a log record may hold.

    - Parameter tree: the demangler's tree of a Swift symbol, nil for any other.
    - Returns: true for a declaration whose context names `PayabliLoggable`, `PayabliLogMessage` or `logDescription`:
      a member of either type, a `logDescription` itself, the witness of it every `PayabliLoggable` conformance
      defines, or a member of an extension constrained to either type; or one whose same-type requirement names one,
      such as a member whose own `where` clause makes `Self` the message's interpolation type.
    """
    return bool(tree and (context_names(tree) | requirement_names(tree)) & VOCABULARY_NAMES)


@dataclass(frozen=True)
class Context:
    """What `object_problems` reads besides the symbols: the allowed symbols, the modules each Swift symbol it calls
    names, the SDK's own modules, the tree of each Swift symbol the SDK defines, the symbols the vocabulary files
    define, and the symbols the SDK defines in its code section."""

    allowed: frozenset[str]
    modules: dict[str, set[str]]
    own: frozenset[str]
    trees: dict[str, Node]
    vocabulary: frozenset[str]
    code: frozenset[str]


def object_problems(name: str, undefined: list[tuple[str, str]], defined: list[tuple[str, str]],
                    context: Context) -> list[str]:
    """Return why one object is refused.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter undefined: the symbols it calls.
    - Parameter defined: the symbols it declares, private ones included.
    - Parameter context: what `call_problem` reads besides the symbol.
    - Returns: one refusal per symbol, empty when the object is allowed.
    """
    problems = [problem for raw, demangled in undefined if (problem := call_problem(name, raw, demangled, context))]
    if name not in VOCABULARY:
        problems += [f"defines {demangled}. What a log record may hold is declared in PayabliLogMessage.swift, "
                     "PayabliError.swift and LoggableVocabularies.swift"
                     for raw, demangled in defined if declares_vocabulary(context.trees.get(raw))]
    if name in VOCABULARY:
        problems += [f"defines {demangled}. {reason}, and VOCABULARY_DEFINITIONS in this check does not list it"
                     for raw, demangled in defined
                     if raw.startswith(("_$s", "$s"))
                     and (reason := unlisted_definition(demangled, context.trees[raw]))]
    for _, demangled in defined:
        conformance = CONFORMANCE.fullmatch(demangled)
        if conformance and conformance["type"] not in LOGGABLE_TYPES:
            problems.append(f"defines {demangled}. Add the type to LOGGABLE_TYPES in this check and to the "
                            "cross-capability tests that build its values")
        mirror = OWN_MIRROR.fullmatch(demangled)
        if mirror and mirror["type"] in LOGGABLE_TYPES:
            problems.append(f"defines {demangled}. A loggable type keeps the mirror Swift gives it, so the "
                            "cross-capability tests walk everything it stores")
    return sorted(set(problems))


def main() -> int:
    """Check the objects under the derived data path in the first argument, against the repository root in the second.

    - Returns: 0 when nothing is refused, 1 when something is, 2 without a derived data path.
    """
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    derived = Path(sys.argv[1]).resolve()
    root = Path(sys.argv[2] if len(sys.argv) > 2 else ".").resolve()
    failed = False

    for relative, expected, constant in PINNED_SOURCES:
        source = root / relative
        digest = hashlib.sha256(source.read_bytes()).hexdigest() if source.is_file() else "missing"
        if digest != expected:
            print(f"{relative}: error: its text is not the one this check was last changed against. Review the "
                  f"change, then set {constant} in Scripts/check-log-symbols.py to {digest}", file=sys.stderr)
            failed = True
    sources = [source for folder in SOURCE_FOLDERS for source in sorted((root / folder).rglob("*.swift"))]
    for problem in manifest_problems(root):
        print(problem, file=sys.stderr)
        failed = True
    for source in sources + sorted(root.glob(MANIFESTS)):
        # Swift reads a NUL as a space, and Python's `\s` does not.
        text = source.read_text(encoding="utf-8", errors="replace").replace("\0", " ")
        found: set[tuple[int, str]] = set()
        for number, line in enumerate(text.split("\n"), 1):
            for pattern, why in SOURCE_RULES:
                if match := pattern.search(line):
                    found.add((number, why))
                    print(f"{source.relative_to(root)}:{number}: error: names {match[0]}, {why}", file=sys.stderr)
                    failed = True
        # The whole text again without its comments, so a comment or a line break between two tokens of a spelling
        # does not hide it.
        code = without_comments(text)
        if source.name.startswith("Package"):
            for match in BRANCHES.finditer(code):
                number = code.count("\n", 0, match.start()) + 1
                print(f"{source.relative_to(root)}:{number}: error: names {match[0]}, so it can build something else "
                      "where it runs", file=sys.stderr)
                failed = True
        for pattern, why in SOURCE_RULES:
            for match in pattern.finditer(code):
                number = code.count("\n", 0, match.start()) + 1
                if (number, why) not in found:
                    found.add((number, why))
                    print(f"{source.relative_to(root)}:{number}: error: names {' '.join(match[0].split())}, {why}",
                          file=sys.stderr)
                    failed = True

    shipped: list[tuple[str, Path]] = []
    missing: list[str] = []
    folders: dict[str, Path] = {}
    for configuration in CONFIGURATIONS:
        found = [(f"{TARGET.fullmatch(path.parents[2].name)['name']}/{path.name}", path)
                 for path in sorted(derived.glob(OBJECTS.format(configuration=configuration)))
                 if not TEST_ONLY.fullmatch(path.parents[2].name)]
        names = {name for name, _ in found}
        missing += [f"{configuration} {target}" for target in sorted(SHIPPED - {name.split("/")[0] for name in names})]
        missing += [f"{configuration} {pinned}" for pinned in (SINK, MESSAGE_OBJECT) if pinned not in names]
        folders |= {f"{configuration} {name.split('/')[0]}": path.parent for name, path in found}
        shipped += found
    if missing:
        layout = OBJECTS.format(configuration="*").removesuffix("/Objects-normal/arm64/*.o")
        folders = sorted({f"{path.parent.name}/{path.name}" for path in derived.glob(layout)})
        print(f"error: no objects for {'; '.join(missing)} under {derived}. Build them first: {BUILDS}. Target "
              f"folders found: {', '.join(folders) or 'none'}", file=sys.stderr)
        return 1

    for problem in compiled_source_problems(folders, root, {os.path.realpath(source) for source in sources}):
        print(problem, file=sys.stderr)
        failed = True

    allowed_file = root / ALLOWED_FILE
    if not allowed_file.is_file():
        print(f"error: {ALLOWED_FILE} is missing", file=sys.stderr)
        return 1
    allowed = frozenset(line.strip() for line in allowed_file.read_text(encoding="utf-8").splitlines()
                        if line.strip() and not line.startswith("#"))
    paths = [path for _, path in shipped]
    undefined, defined = symbols(paths, ["-u"]), symbols(paths, ["-U"])
    # What each object defines in its code section, which a descriptor never is.
    code = symbols(paths, ["-U", "-s", "__TEXT", "__text"])
    unread: set[Path] = set()
    for path, names in selectors(paths).items():
        if not names and any(raw.startswith("_objc_msgSendSuper") for raw, _ in undefined[path]):
            unread.add(path)
        if names:
            # An older compiler sends every message through `objc_msgSend` instead of a stub per selector; the
            # selectors are still in this object's `__objc_selrefs`, each read below as its stub. Without one read,
            # the bare send stays and is refused as a lookup.
            undefined[path] = [(raw, name) for raw, name in undefined[path] if raw != "_objc_msgSend"]
        undefined[path] += [(f"_objc_msgSend${name}", f"_objc_msgSend${name}") for name in names]
    context = Context(allowed, modules([raw for path in paths for raw, _ in undefined[path]]),
                      frozenset(name.split("/")[0] for name, _ in shipped),
                      trees([raw for path in paths for raw, _ in defined[path]]),
                      frozenset(raw for name, path in shipped if name in VOCABULARY for raw, _ in defined[path]),
                      frozenset(raw for path in paths for raw, _ in code[path]))
    owners: dict[str, set[str]] = {}
    for name, path in shipped:
        for raw, _ in defined[path]:
            owners.setdefault(raw, set()).add(name)
    problems: set[str] = {f"{name}: error: sends to a superclass, and no selector was read from it"
                          for name, path in shipped if path in unread}
    for name, path in shipped:
        if name == SINK and not any(raw.lstrip("_").startswith(UNIFIED_LOG_PREFIXES) for raw, _ in undefined[path]):
            problems.add(f"{SINK}: error: calls no unified-log function in {path.parents[3].name}, so the symbols "
                         "read here are not the ones a build writes")
        if name == SINK and path.parents[3].name.startswith("Release"):
            clear = clear_formats(path)
            problems |= {f"{SINK}: error: writes {text!r} in {path.parents[3].name}, which a release build must "
                         "write private" for text in clear or ()}
            if clear is None:
                problems.add(f"{SINK}: error: holds no unified-log format in {path.parents[3].name}, so what it "
                             "writes was not read")
        problems |= {f"{name}: error: {problem}" for problem in object_problems(name, undefined[path], defined[path],
                                                                                context)}
        problems |= set(foreign_references(name, undefined[path], owners, context)
                        if name in VOCABULARY or name == SINK else ())
    for problem in sorted(problems):
        print(problem, file=sys.stderr)
    return 1 if problems or failed else 0


if __name__ == "__main__":
    sys.exit(main())

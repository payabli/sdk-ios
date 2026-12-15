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
  * no Swift file under SOURCE_FOLDERS holds a name in SOURCE_RULES, even in a comment;
  * only the three vocabulary files define a `PayabliLoggable` conformance, a `logDescription` or a
    `PayabliLogMessage` member;
  * every other file calls only the `PayabliLogMessage` members a literal with interpolation compiles to, and `+`;
  * the sink's text is the one this check was last changed against.

What it does not see: a write to a file, such as one opened at `/dev/stderr`, a message the Swift runtime prints
about a misuse, such as a crash or a checked continuation never resumed, with a string the caller passed, a value or a
function pointer forged with `unsafeBitCast`, a manifest that compiles another file as the sink or adds a target in
another language, and code compiled only for x86_64.

    python3 Scripts/check-log-symbols.py <derived data path> [repository root]
"""

from __future__ import annotations

import hashlib
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

SINK_SOURCE = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
SINK_SHA256 = "248e22f477bc56abd9406dc7de4d76ed615f4311b332e87a5b949f336b262abd"
SINK = "PayabliSDKCore/UnifiedLogSink.o"
VOCABULARY = {"PayabliSDKCore/PayabliLogMessage.o", "PayabliSDKCore/PayabliError.o",
              "PayabliSDKTapToPay/LoggableVocabularies.o"}
SHIPPED = {"PayabliCardReaderCore", "PayabliSDKCore", "PayabliSDKPayIn", "PayabliSDKTapToPay", "PayabliSDKTelemetry"}
# Each build the check needs. Release is built without optimization, so the objects hold the SDK's own calls rather
# than framework code inlined into them. Only arm64 is read: an x86_64 object names no selector in its calls.
CONFIGURATIONS = ("Debug-iphonesimulator", "Release-iphoneos", "Release-iphonesimulator")
OBJECTS = "Build/Intermediates.noindex/*.build/{configuration}/*.build/Objects-normal/arm64/*.o"
BUILDS = (
    "xcodebuild build-for-testing -scheme PayabliSDK-Package -destination 'platform=iOS Simulator,name=<device>' "
    "-derivedDataPath <path>, and for each of 'generic/platform=iOS' and 'generic/platform=iOS Simulator': "
    "xcodebuild build -scheme PayabliSDK-Package -configuration Release -destination <it> -derivedDataPath <path> "
    "SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=singlefile"
)
TARGET = re.compile(r"(?P<name>.+)-[a-z]\.build")
# A test bundle is a product of its own; the fixtures target is a target that only test bundles link.
TEST_ONLY = re.compile(r".+Tests-p\.build|PayabliSDKTestUtils-t\.build")

# The unified log's C functions, by prefix, and its Swift module. Only the sink calls them.
UNIFIED_LOG_PREFIXES = ("os_log", "os_signpost", "os_activity", "os_trace", "os_state")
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
# passes static strings. Swift code reaches them only through a BINDING attribute or a SHIMS module.
C_ALLOWED = {"_swift_stdlib_reportUnimplementedInitializerInFile", "_swift_stdlib_reportUnimplementedInitializer"}
BINDING = re.compile(r"_silgen_name|_cdecl|_extern\b|(?<![\w@])@c\b")
# The runtime's shims modules, such as `SwiftShims`, declare functions the compiler's code calls, the reporters above
# among them.
SHIMS = re.compile(r"\b\w*Shims\b")
# The standard library's functions bound to a runtime symbol the allowed list holds. These find a type by its mangled
# name. The others in the interfaces of the modules in MODULES read or write a key path, report a throw, or run an
# actor or a task.
RUNTIME_LOOKUP = re.compile(r"\b_getTypeByMangledNameIn\w*")
# What a Swift file under SOURCE_FOLDERS may not name, even in a comment, and why.
SOURCE_RULES = (
    (BINDING, "which binds a symbol by name past the checks on calls. Call a declaration instead"),
    (SHIMS, "a runtime shims module, which declares functions only the compiler's code calls. Use the standard "
            "library instead"),
    (RUNTIME_LOOKUP, "which finds a type by its mangled name through a runtime function allowed for the compiler. "
                     "Name the type in code instead"),
)
SOURCE_FOLDERS = ("Sources", "ThirdParty")
# Every symbol that is not Swift's, measured from the builds above. A register variant of a retain or release, and a
# module's autolink marker, differ by compiler and are allowed by shape.
ALLOWED_FILE = "Scripts/log-symbols-allowed.txt"
ALLOWED_SHAPE = re.compile(r"_objc_(?:retain|release)_x\d+|__swift_FORCE_LOAD_\$_\w+")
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
# in the public interfaces of the modules in MODULES. A write to a file by its path is a stated limit, and a network
# send is not a write to the log. Combine's `print` operator returns a `Publishers.Print`, and `DispatchIO` is
# `__C.OS_dispatch_io`.
WRITERS = (
    "Swift.print", "Swift.debugPrint", "Swift.dump", "Swift._print_unlocked", "Swift._debugPrint_unlocked",
    "Foundation.NSLog", "Darwin.stdout", "Darwin.stderr",
    "MetricKit.mxSignpost", "SwiftUI.View._printChanges",
    "SwiftUI.View._logChanges", "SwiftUI.ViewModifier._printChanges", "SwiftUI.ViewModifier._logChanges",
    "Combine.Publishers.Print", "__C.NSFileHandle", "__C.OS_dispatch_io",
)
# These make a selector or find a type from a runtime string, as `sel_registerName` and `objc_getClass` do.
# RUNTIME_LOOKUP names the others, which compile to a call of a runtime symbol.
SWIFT_LOOKUPS = ("ObjectiveC.Selector.init", "Swift._typeByName")
SWIFT_LOOKUP = re.compile(rf"(?<![\w.])(?:{'|'.join(re.escape(name) for name in SWIFT_LOOKUPS)})(?=[(<.\s]|$)")
WRITER = re.compile(rf"(?<![\w.])(?:{'|'.join(re.escape(name) for name in WRITERS)})(?=[(<.\s]|$)")

# A declaration, as the demangler prints it. A compiler helper about a type, such as `outlined destroy of`, is none.
CONFORMANCE = re.compile(
    r"^(?:protocol conformance descriptor|protocol witness table|protocol witness) for "
    r".*: PayabliSDKCore\.PayabliLoggable in "
)
ENTITY = re.compile(r"^(?:static )?(?:\(extension in [^)]*\):)?(?P<entity>[^\s(<:]*)")
MESSAGE = "PayabliSDKCore.PayabliLogMessage."
MESSAGE_MEMBER = re.compile(rf"(?<![\w.]){re.escape(MESSAGE)}(?P<member>.*)")
ALLOWED_MEMBER = re.compile(
    r"init\((?:stringLiteral|stringInterpolation):"
    r"|StringInterpolation\.(?:init\(literalCapacity:|appendLiteral\(|appendInterpolation[(<])"
    r"|\+ infix\("
)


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
    if SWIFT_LOOKUP.search(demangled):
        return f"calls {demangled}, which finds a method or a type by its name"
    if name != SINK and ((function or "").lstrip("_").startswith(UNIFIED_LOG_PREFIXES)
                         or "os" in context.modules.get(raw, set())):
        return (f"calls {demangled}, from the unified log's module. Only {SINK_SOURCE} uses it; log through "
                "PayabliLogger")
    member = MESSAGE_MEMBER.search(demangled)
    if name not in VOCABULARY and member and not ALLOWED_MEMBER.match(member["member"]):
        return f"calls {demangled}. Build a PayabliLogMessage from a literal with interpolation"
    if function is not None and raw not in context.allowed and not ALLOWED_SHAPE.fullmatch(raw):
        return (f"calls {raw}, which {ALLOWED_FILE} does not list. List it once it is shown to write nothing to the "
                "log or the console and to find nothing by its name")
    unknown = sorted(context.modules.get(raw, set()) - MODULES - context.own)
    if unknown:
        return (f"calls {demangled}, from {', '.join(unknown)}. Add a module to MODULES in this check "
                "once it is shown to reach no log or console writer")
    return None


def without_generics(text: str) -> str:
    """Return a demangled symbol without its generic clauses, such as `< where A: Swift.StringProtocol>`.

    - Parameter text: a demangled symbol.
    - Returns: the symbol with each `<...>` clause removed, nested ones included. An arrow's `>` closes none.
    """
    kept, depth, previous = [], 0, ""
    for char in text:
        if char == "<":
            depth += 1
        elif char == ">" and previous != "-" and depth:
            depth -= 1
        elif not depth:
            kept.append(char)
        previous = char
    return "".join(kept)


def declares_vocabulary(demangled: str) -> bool:
    """Return whether a defined symbol declares what a log record may hold.

    - Parameter demangled: a demangled symbol.
    - Returns: true for a `PayabliLoggable` conformance, a `logDescription` or a `PayabliLogMessage` member.
    """
    entity = ENTITY.match(without_generics(demangled))["entity"]
    return bool(CONFORMANCE.search(demangled)) or bool(re.search(r"\.logDescription(?:\.|$)", entity)) or \
        entity.startswith(MESSAGE)


@dataclass(frozen=True)
class Context:
    """What `call_problem` reads besides the symbol: the allowed symbols, the modules each Swift symbol names, and the
    SDK's own modules."""

    allowed: frozenset[str]
    modules: dict[str, set[str]]
    own: frozenset[str]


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
                     for _, demangled in defined if declares_vocabulary(demangled)]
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

    sink_source = root / SINK_SOURCE
    digest = hashlib.sha256(sink_source.read_bytes()).hexdigest() if sink_source.is_file() else "missing"
    if digest != SINK_SHA256:
        print(f"{SINK_SOURCE}: error: its text is not the one this check was last changed against. Review the "
              f"change, then set SINK_SHA256 in Scripts/check-log-symbols.py to {digest}", file=sys.stderr)
        failed = True
    for folder in SOURCE_FOLDERS:
        for source in sorted((root / folder).rglob("*.swift")):
            for number, line in enumerate(source.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                for pattern, why in SOURCE_RULES:
                    if match := pattern.search(line):
                        print(f"{source.relative_to(root)}:{number}: error: names {match[0]}, {why}", file=sys.stderr)
                        failed = True

    shipped: list[tuple[str, Path]] = []
    missing: list[str] = []
    for configuration in CONFIGURATIONS:
        found = [(f"{TARGET.fullmatch(path.parents[2].name)['name']}/{path.name}", path)
                 for path in sorted(derived.glob(OBJECTS.format(configuration=configuration)))
                 if not TEST_ONLY.fullmatch(path.parents[2].name)]
        names = {name for name, _ in found}
        missing += [f"{configuration} {target}" for target in sorted(SHIPPED - {name.split("/")[0] for name in names})]
        missing += [f"{configuration} {SINK}"] if SINK not in names else []
        shipped += found
    if missing:
        print(f"error: no objects for {'; '.join(missing)} under {derived}. Build them first: {BUILDS}",
              file=sys.stderr)
        return 1

    allowed_file = root / ALLOWED_FILE
    if not allowed_file.is_file():
        print(f"error: {ALLOWED_FILE} is missing", file=sys.stderr)
        return 1
    allowed = frozenset(line.strip() for line in allowed_file.read_text(encoding="utf-8").splitlines()
                        if line.strip() and not line.startswith("#"))
    paths = [path for _, path in shipped]
    undefined, defined = symbols(paths, ["-u"]), symbols(paths, ["-U"])
    unread: set[Path] = set()
    for path, names in selectors(paths).items():
        if not names and any(raw.startswith("_objc_msgSendSuper") for raw, _ in undefined[path]):
            unread.add(path)
        undefined[path] += [(f"_objc_msgSend${name}", f"_objc_msgSend${name}") for name in names]
    context = Context(allowed, modules([raw for path in paths for raw, _ in undefined[path]]),
                      frozenset(name.split("/")[0] for name, _ in shipped))
    problems: set[str] = {f"{name}: error: sends to a superclass, and no selector was read from it"
                          for name, path in shipped if path in unread}
    for name, path in shipped:
        if name == SINK and not any(raw.lstrip("_").startswith(UNIFIED_LOG_PREFIXES) for raw, _ in undefined[path]):
            problems.add(f"{SINK}: error: calls no unified-log function in {path.parents[3].name}, so the symbols "
                         "read here are not the ones a build writes")
        problems |= {f"{name}: error: {problem}" for problem in object_problems(name, undefined[path], defined[path],
                                                                                context)}
    for problem in sorted(problems):
        print(problem, file=sys.stderr)
    return 1 if problems or failed else 0


if __name__ == "__main__":
    sys.exit(main())

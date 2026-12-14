#!/usr/bin/env python3
"""Fail when the compiled SDK can write to the log or the console anywhere but the unified-log sink, or when a file
outside the three that declare it widens what a log record may hold.

It reads the object files a Debug build leaves, one per source file. A call into another file or module is an
undefined symbol of the caller's object, and a declaration is a defined one, so no spelling in the source hides
either: not an attribute, an access level, a re-exporting import, a comment that switches a lint rule off, a symbol
binding, or a vendored or linked folder.

The checks:
  * no object but the sink's calls a unified-log function or the `os` module;
  * no object calls a function in WRITERS, C_WRITERS or LOOKUPS, or one starting with a prefix in C_PREFIXES;
  * only the three vocabulary files define a `PayabliLoggable` conformance, a `logDescription` or a
    `PayabliLogMessage` member;
  * every other file calls only the `PayabliLogMessage` members a literal with interpolation compiles to, and `+`;
  * the sink's text is the one this check was last changed against.

What it does not see: a write to a file, such as one opened at `/dev/stderr`, and the message of a crash.

    python3 Scripts/check-log-symbols.py <derived data path> [repository root]
"""

from __future__ import annotations

import hashlib
import re
import subprocess
import sys
from pathlib import Path

SINK_SOURCE = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
SINK_SHA256 = "248e22f477bc56abd9406dc7de4d76ed615f4311b332e87a5b949f336b262abd"
SINK = "PayabliSDKCore/UnifiedLogSink.o"
VOCABULARY = {"PayabliSDKCore/PayabliLogMessage.o", "PayabliSDKCore/PayabliError.o",
              "PayabliSDKTapToPay/LoggableVocabularies.o"}
SHIPPED = {"PayabliCardReaderCore", "PayabliSDKCore", "PayabliSDKPayIn", "PayabliSDKTapToPay", "PayabliSDKTelemetry"}
OBJECTS = "Build/Intermediates.noindex/*.build/Debug-*/*.build/Objects-normal/*/*.o"
TARGET = re.compile(r"(?P<name>.+)-[a-z]\.build")
# A test bundle is a product of its own; the fixtures target is a target that only test bundles link.
TEST_ONLY = re.compile(r".+Tests-p\.build|PayabliSDKTestUtils-t\.build")

# The unified log's C functions, by prefix, and its Swift module. Only the sink calls them.
UNIFIED_LOG_PREFIXES = ("os_log", "os_signpost", "os_activity", "os_trace", "os_state")
UNIFIED_LOG_MODULE = re.compile(r"(?<![\w.])os\.|\(extension in os\)")
# C names, without the leading underscore Mach-O adds. A C function answers to `@_silgen_name` whether or not any
# module declares it, so these are refused in every object, the sink's included.
C_WRITERS = {
    "NSLog", "NSLogv", "CFLog", "CFLogv", "syslog", "vsyslog", "puts", "putc", "putchar", "putc_unlocked",
    "putchar_unlocked", "printf", "vprintf", "fprintf", "vfprintf", "fputs", "fputc", "fwrite", "perror", "CFShow",
    "CFShowStr", "write", "pwrite", "writev", "dprintf", "vdprintf", "fdopen", "funopen", "__stdoutp", "__stderrp",
    "syscall", "__syscall", "OBJC_CLASS_$_NSFileHandle",
}
C_PREFIXES = ("asl_", "_simple_asl", "_CFLog", "swift_report", "_swift_stdlib_report", "objc_msgSend$performSelector")
# The compiler emits this one for a view that does not override an initializer, with only constants.
C_ALLOWED = {"_swift_stdlib_reportUnimplementedInitializerInFile"}
LOOKUPS = {
    "dlsym", "dlvsym", "dlopen", "NSAddressOfSymbol", "NSLookupSymbolInImage", "NSLookupAndBindSymbol",
    "CFBundleGetFunctionPointerForName", "CFBundleGetFunctionPointersForNames", "CFBundleGetDataPointerForName",
    "CFBundleGetDataPointersForNames", "NSSelectorFromString", "sel_registerName", "sel_getUid", "objc_getClass",
    "objc_lookUpClass", "objc_getRequiredClass", "objc_msgSend",
}
# A Darwin variant of a C function carries one of these after its name.
DARWIN_VARIANT = re.compile(r"(?:\$(?:UNIX2003|DARWIN_EXTSN|NOCANCEL|INODE64|1050))+$")
# Swift declarations, as the demangler names them. Combine's `print` operator returns a `Publishers.Print`.
WRITERS = (
    "Swift.print", "Swift.debugPrint", "Swift.dump", "Swift._print_unlocked", "Swift._debugPrint_unlocked",
    "Foundation.NSLog", "Darwin.stdout", "Darwin.stderr", "MetricKit.mxSignpost", "SwiftUI.View._printChanges",
    "SwiftUI.ViewModifier._printChanges", "SwiftUI.ViewModifier._logChanges", "Combine.Publishers.Print",
    "__C.NSFileHandle",
)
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
    raw = sorted({symbol for path in objects for symbol in listed[path]})
    names = dict(zip(raw, run(["xcrun", "swift-demangle", "--compact"], "\n".join(raw) + "\n").split("\n")))
    return {path: [(symbol, names.get(symbol, symbol)) for symbol in listed[path]] for path in objects}


def c_name(symbol: str) -> str | None:
    """Return the C name of a symbol that is not Swift's, without its Mach-O underscore and Darwin variant.

    - Parameter symbol: a raw symbol.
    - Returns: the name, or nil for a Swift symbol.
    """
    if symbol.startswith(("_$s", "$s")):
        return None
    return DARWIN_VARIANT.sub("", symbol[1:] if symbol.startswith("_") else symbol)


def call_problem(name: str, raw: str, demangled: str) -> str | None:
    """Return why one object may not call one symbol.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter raw: the symbol as the object names it.
    - Parameter demangled: the same symbol, demangled.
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
    if name != SINK and ((function or "").lstrip("_").startswith(UNIFIED_LOG_PREFIXES)
                         or UNIFIED_LOG_MODULE.search(demangled)):
        return f"calls {demangled}. Only {SINK_SOURCE} writes to the unified log; log through PayabliLogger"
    member = MESSAGE_MEMBER.search(demangled)
    if name not in VOCABULARY and member and not ALLOWED_MEMBER.match(member["member"]):
        return f"calls {demangled}. Build a PayabliLogMessage from a literal with interpolation"
    return None


def declares_vocabulary(demangled: str) -> bool:
    """Return whether a defined symbol declares what a log record may hold.

    - Parameter demangled: a demangled symbol.
    - Returns: true for a `PayabliLoggable` conformance, a `logDescription` or a `PayabliLogMessage` member.
    """
    entity = ENTITY.match(demangled)["entity"]
    return bool(CONFORMANCE.search(demangled)) or bool(re.search(r"\.logDescription(?:\.|$)", entity)) or \
        entity.startswith(MESSAGE)


def object_problems(name: str, undefined: list[tuple[str, str]], defined: list[tuple[str, str]]) -> list[str]:
    """Return why one object is refused.

    - Parameter name: the object, as `<target>/<file>.o`.
    - Parameter undefined: the symbols it calls.
    - Parameter defined: the symbols it declares, private ones included.
    - Returns: one refusal per symbol, empty when the object is allowed.
    """
    problems = [problem for raw, demangled in undefined if (problem := call_problem(name, raw, demangled))]
    if name not in VOCABULARY:
        problems += [f"defines {demangled}. What a log record may hold is declared in PayabliLogMessage.swift, "
                     "PayabliError.swift and LoggableVocabularies.swift"
                     for _, demangled in defined if declares_vocabulary(demangled)]
    return sorted(set(problems))


def main() -> int:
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

    shipped = [(f"{TARGET.fullmatch(path.parents[2].name)['name']}/{path.name}", path)
               for path in sorted(derived.glob(OBJECTS)) if not TEST_ONLY.fullmatch(path.parents[2].name)]
    names = {name for name, _ in shipped}
    missing = sorted(SHIPPED - {name.split("/")[0] for name in names}) + ([SINK] if SINK not in names else [])
    if missing:
        print(f"error: no Debug objects for {', '.join(missing)} under {derived}; build the PayabliSDK-Package "
              "scheme first", file=sys.stderr)
        return 1

    paths = [path for _, path in shipped]
    undefined, defined = symbols(paths, ["-u"]), symbols(paths, ["-U"])
    for name, path in shipped:
        if name == SINK and not any(raw.lstrip("_").startswith(UNIFIED_LOG_PREFIXES) for raw, _ in undefined[path]):
            print(f"{SINK}: error: calls no unified-log function, so the symbols read here are not the ones a "
                  "build writes", file=sys.stderr)
            failed = True
        for problem in object_problems(name, undefined[path], defined[path]):
            print(f"{name}: error: {problem}", file=sys.stderr)
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

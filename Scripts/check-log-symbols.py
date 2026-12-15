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
  * only the three vocabulary files define a `PayabliLoggable` conformance, a `logDescription` or a
    `PayabliLogMessage` member, and what those declarations run calls no declaration of another SDK file;
  * every other file calls only the `PayabliLogMessage` members a literal with interpolation compiles to, and `+`;
  * the sink's text is the one this check was last changed against.

What it does not see: a write to a file, such as one opened at `/dev/stderr`, a message the Swift runtime prints
about a misuse, such as a crash or a checked continuation never resumed, with a string the caller passed, a value or a
function pointer made by reinterpreting memory (`unsafeBitCast`, `load(as:)`), a call a vocabulary declaration makes
through a protocol, a class's method table or a function value, the raw value a type taking the default
`logDescription` returns, compiler flags passed outside the manifest, a manifest that compiles another file as the
sink or adds a target outside SOURCE_FOLDERS or in another language, and code compiled only for x86_64.

    python3 Scripts/check-log-symbols.py <derived data path> [repository root]
"""

from __future__ import annotations

import bisect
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
# passes static strings. Swift code reaches them through a BINDING attribute, a SHIMS module, or the standard
# library's `_unimplementedInitializer`, which stops the app right after it reports: a crash, a stated limit.
C_ALLOWED = {"_swift_stdlib_reportUnimplementedInitializerInFile", "_swift_stdlib_reportUnimplementedInitializer"}
# Attributes that bind a declaration to a symbol by name, or give it a name or a role its own name does not show.
BINDING = re.compile(r"_silgen_name|_cdecl|_extern\b|_implements\b|_dynamicReplacement\b"
                     r"|(?<![\w@])@abi\b|(?<![\w@])@c\b")
# The runtime's shims modules, such as `SwiftShims`, declare functions the compiler's code calls, the reporters above
# among them.
SHIMS = re.compile(r"\b\w*Shims\b")
# The standard library's functions bound to a runtime symbol the allowed list holds. These find a type by its mangled
# name. The others in the interfaces of the modules in MODULES read or write a key path, report a throw, or run an
# actor or a task.
RUNTIME_LOOKUP = re.compile(r"\b_getTypeByMangledNameIn\w*")
# The standard library's builtin literal initializers, such as `StaticString(_builtinUnicodeScalarLiteral:)`, and the
# accessors that hand out the builtin values they take, such as `UInt32._value`.
BUILTIN = re.compile(r"\b_(?:builtin\w*|value|rawValue)\b")
# Settings that pass the compiler a flag or rename a module, past every rule above.
COMPILER_FLAGS = re.compile(r"\b(?:unsafeFlags|moduleAliases)\b")
# What a Swift file under SOURCE_FOLDERS may not name, even in a comment, and why.
SOURCE_RULES = (
    (BINDING, "which binds a symbol by name, or names one differently from its source, past the checks. Use a "
              "plain declaration instead"),
    (SHIMS, "a runtime shims module, which declares functions only the compiler's code calls. Use the standard "
            "library instead"),
    (RUNTIME_LOOKUP, "which finds a type by its mangled name through a runtime function allowed for the compiler. "
                     "Name the type in code instead"),
    (BUILTIN, "which makes a literal-only type, such as StaticString, from a runtime value. Write a literal instead"),
    (COMPILER_FLAGS, "which passes the compiler a flag or renames a module past these checks. Change the code "
                     "instead"),
)
SOURCE_FOLDERS = ("Sources", "ThirdParty")
# The package manifests, read with SOURCE_RULES too.
MANIFESTS = "Package*.swift"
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
# A selector made through its literal conformance, as `T(stringLiteral:)` in a generic function does.
SELECTOR_LITERAL = re.compile(r"ObjectiveC\.Selector : Swift\.ExpressibleBy")
WRITER = re.compile(rf"(?<![\w.])(?:{'|'.join(re.escape(name) for name in WRITERS)})(?=[(<.\s]|$)")

# The names that say what a log record may hold. A declaration whose context names one, in a `where` clause too,
# extends what may be logged.
VOCABULARY_NAMES = {"PayabliLoggable", "PayabliLogMessage", "logDescription"}
# Compiler helpers about a type, as the demangler's tree names them. Another file's object may define one a vocabulary
# declaration calls, and none holds a decision of that file's.
HELPER_KINDS = {"LazyProtocolWitnessTableAccessor", "TypeMetadataAccessFunction"}
# A line of `objdump -r` naming a relocation: the address it patches and the symbol it names.
RELOCATION = re.compile(r"\s+(?P<address>[0-9a-f]+):\s+ARM64_RELOC_\w+\s+(?P<symbol>\S+)")
# One line of the demangler's tree: its depth, its kind, and the name or index it holds.
TREE_LINE = re.compile(r'(?P<indent>(?:  )*)kind=(?P<kind>\w+)(?:, text="(?P<text>.*)"|, index=-?\d+)?')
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
    if SWIFT_LOOKUP.search(demangled) or SELECTOR_LITERAL.search(demangled):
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
    of a constrained extension. A declaration's own type, and the type a compiler helper such as `outlined copy of` is
    about, are not its context.

    - Parameter node: a node of the demangler's tree.
    - Parameter in_signature: whether the node is inside a generic signature, whose requirements are context.
    - Returns: the text of every `Identifier` reached.
    """
    names = {node.text} if node.kind == "Identifier" else set()
    in_signature = in_signature or node.kind == "DependentGenericSignature"
    for child in node.children:
        if in_signature or child.kind not in ("Type", "LabelList"):
            names |= context_names(child, in_signature)
    return names


def functions(path: Path) -> list[str]:
    """Return the functions an object defines, in the order of their addresses.

    - Parameter path: the object file.
    - Returns: each symbol `nm` lists in the object's code, with its address.
    """
    return [symbol for _, symbol in function_starts(path)]


def function_starts(path: Path) -> list[tuple[int, str]]:
    """Return the address and the symbol of each function an object defines.

    - Parameter path: the object file.
    - Returns: pairs of an address and a symbol `nm` lists in the object's code, in address order.
    """
    found = []
    for line in run(["xcrun", "nm", "-n", "-U", str(path)]).splitlines():
        address, kind, symbol = (line.split(maxsplit=2) + ["", "", ""])[:3]
        if kind in ("t", "T"):
            found.append((int(address, 16), symbol))
    return found


def references(path: Path) -> dict[str, set[str]]:
    """Return the symbols each function of an object refers to, from its relocations: the ones it calls and the ones
    whose address it takes.

    - Parameter path: the object file.
    - Returns: for each symbol at the start of a function, every symbol a relocation inside that function names.
    """
    starts: dict[int, list[str]] = {}
    for address, symbol in function_starts(path):
        starts.setdefault(address, []).append(symbol)
    order = sorted(starts)
    found: dict[str, set[str]] = {symbol: set() for symbols in starts.values() for symbol in symbols}
    for line in run(["xcrun", "objdump", "-d", "-r", "--no-show-raw-insn", str(path)]).splitlines():
        if (match := RELOCATION.fullmatch(line)) and order:
            start = order[max(bisect.bisect_right(order, int(match["address"], 16)) - 1, 0)]
            for symbol in starts[start]:
                found[symbol].add(match["symbol"])
    return found


def borrowed_decisions(name: str, path: Path, defined: list[tuple[str, str]], owners: dict[str, set[str]],
                       context: Context) -> list[str]:
    """Return the functions of other SDK files that a vocabulary object's own declarations reach.

    - Parameter name: the vocabulary object, as `<target>/<file>.o`.
    - Parameter path: its file.
    - Parameter defined: the symbols it defines, raw and demangled.
    - Parameter owners: for each function a shipped object outside the vocabulary defines, those objects.
    - Parameter context: the trees of the symbols.
    - Returns: one refusal for each declaration reached, from a conformance, a `logDescription` or a message member,
      or from a function of the same object one of them calls.
    """
    refers = references(path)
    names = dict(defined)
    queue = [raw for raw, _ in defined
             if raw in refers and declares_vocabulary(context.trees.get(raw))]
    reached, problems = set(queue), []
    while queue:
        caller = queue.pop()
        for symbol in sorted(refers[caller]):
            tree = context.trees.get(symbol)
            if symbol in refers and symbol not in reached:
                reached.add(symbol)
                queue.append(symbol)
            elif symbol not in names and owners.get(symbol) and tree and tree.children and \
                    tree.children[0].kind not in HELPER_KINDS:
                problems.append(f"{names.get(caller, caller)} reaches {context.demangled.get(symbol, symbol)}, which "
                                f"{', '.join(sorted(owners[symbol]))} declares. Write what a log record holds in the "
                                "vocabulary files")
    return problems


def declares_vocabulary(tree: Node | None) -> bool:
    """Return whether a defined symbol declares what a log record may hold.

    - Parameter tree: the demangler's tree of a Swift symbol, nil for any other.
    - Returns: true for a declaration whose context names `PayabliLoggable`, `PayabliLogMessage` or `logDescription`:
      a member of either type, a `logDescription` itself, the witness of it every `PayabliLoggable` conformance
      defines, or a member of an extension constrained to either type.
    """
    return bool(tree and context_names(tree) & VOCABULARY_NAMES)


@dataclass(frozen=True)
class Context:
    """What `object_problems` reads besides the symbols: the allowed symbols, the modules each Swift symbol it calls
    names, the SDK's own modules, the tree of each Swift symbol it defines or a vocabulary object refers to, and each
    of those symbols demangled."""

    allowed: frozenset[str]
    modules: dict[str, set[str]]
    own: frozenset[str]
    trees: dict[str, Node]
    demangled: dict[str, str]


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
    sources = [source for folder in SOURCE_FOLDERS for source in sorted((root / folder).rglob("*.swift"))]
    for source in sources + sorted(root.glob(MANIFESTS)):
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
    referred = [raw for name, path in shipped if name in VOCABULARY for raw, _ in undefined[path]]
    context = Context(allowed, modules([raw for path in paths for raw, _ in undefined[path]]),
                      frozenset(name.split("/")[0] for name, _ in shipped),
                      trees([raw for path in paths for raw, _ in defined[path]] + referred),
                      demangle(referred))
    owners: dict[str, set[str]] = {}
    for name, path in shipped:
        for raw in functions(path) if name not in VOCABULARY else ():
            owners.setdefault(raw, set()).add(name)
    problems: set[str] = {f"{name}: error: sends to a superclass, and no selector was read from it"
                          for name, path in shipped if path in unread}
    for name, path in shipped:
        if name == SINK and not any(raw.lstrip("_").startswith(UNIFIED_LOG_PREFIXES) for raw, _ in undefined[path]):
            problems.add(f"{SINK}: error: calls no unified-log function in {path.parents[3].name}, so the symbols "
                         "read here are not the ones a build writes")
        problems |= {f"{name}: error: {problem}" for problem in object_problems(name, undefined[path], defined[path],
                                                                                context)}
        if name in VOCABULARY:
            problems |= {f"{name}: error: {problem}"
                         for problem in borrowed_decisions(name, path, defined[path], owners, context)}
    for problem in sorted(problems):
        print(problem, file=sys.stderr)
    return 1 if problems or failed else 0


if __name__ == "__main__":
    sys.exit(main())

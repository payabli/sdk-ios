#!/usr/bin/env python3
"""Test the two guards that keep log writers out of everything but the unified-log sink.

  * Scripts/check-log-imports.py, run against fixture trees and against this repository, and each system module
    it allows, compiled against the iOS SDK to show it reaches no log writer;
  * the `unified_log_writer_outside_sink` and `function_bound_by_symbol_name` rules in .swiftlint.yml, run by
    SwiftLint against fixture files.

Each refused case must be refused, each allowed case must pass, and so must the repository. `--mutate` then
breaks each guarantee listed in MUTATIONS, one at a time and in a copy, and fails unless some case changes its
verdict, so a guarantee no case depends on is reported rather than trusted.

    python3 Scripts/tests/check-log-imports-test.py [--mutate]
"""

from __future__ import annotations

import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path

CHECK = Path(__file__).resolve().parents[1] / "check-log-imports.py"
REPO = CHECK.parents[1]
LINT_CONFIG = REPO / ".swiftlint.yml"
WRITER_RULE = "unified_log_writer_outside_sink"
SYMBOL_RULE = "function_bound_by_symbol_name"
SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
PROBE = "Sources/PayabliSDKCore/Probe.swift"
REFUSED_PROBE = f"{PROBE}: error:"
VENDORED = "ThirdParty/PayabliCardReaderCoreSource/Sources/Reader.swift"
XCRUN = shutil.which("xcrun") or "/usr/bin/xcrun"
# A compiler that answers like the real one except where a case says otherwise.
FAKE_COMPILERS = {
    "an empty import listing": 'out = "" if "-emit-imported-modules" in sys.argv else out',
    "the older parse format": 'out = re.sub(r\'module="([^"]+)"\', r"\'\\1\'", out)',
}
FAKE_XCRUN = """#!{python}
import re, subprocess, sys
run = subprocess.run([{xcrun!r}, *sys.argv[1:]], capture_output=True, text=True, check=False, timeout=60)
out = run.stdout
{rewrite}
sys.stdout.write(out)
sys.stderr.write(run.stderr)
sys.exit(run.returncode)
"""
# Every name a module could hand a file that writes to the unified log.
LOG_WRITERS = ("Logger", "OSLog", "OSSignposter", "os_log", "os_signpost", "mxSignpost")


@dataclass
class ImportCase:
    label: str
    probe: str | None = "import Foundation\n"
    sink: str | None = "import Foundation\nprivate import os\n"
    files: dict[str, str] = field(default_factory=dict)
    refused: str | None = None
    compiler: str | None = None


@dataclass
class WriterCase:
    label: str
    source: str
    path: str = PROBE
    refused: bool = True
    rule: str = WRITER_RULE


def symbol(label: str, source: str, **options) -> WriterCase:
    return WriterCase(label, source, rule=SYMBOL_RULE, **options)


def spelling(label: str, text: str, module: str = "os") -> ImportCase:
    reason = "." if module in ("os", "OSLog") else ", which no test"
    return ImportCase(f"refuses {label}", probe=text, refused=f"{REFUSED_PROBE} imports {module}{reason}")


def sink_import(label: str, sink: str) -> ImportCase:
    return ImportCase(f"refuses a sink when {label}", sink=sink, refused=f"{SINK}: error: imports os other than")


def directive(label: str, text: str) -> ImportCase:
    return ImportCase(f"refuses {label}", probe=text, refused="beside other text")


def allowed(label: str, text: str) -> ImportCase:
    return ImportCase(f"allows {label}", probe=text)


IMPORT_CASES = [
    spelling("internal import os", "internal import os\n"),
    spelling("public import OSLog", "public import OSLog\n", "OSLog"),
    spelling("package import os", "package import os\n"),
    spelling("fileprivate import os", "fileprivate import os\n"),
    spelling("private import OSLog", "private import OSLog\n", "OSLog"),
    spelling("@preconcurrency import os.log", "@preconcurrency import os.log\n"),
    spelling("@_implementationOnly import os", "@_implementationOnly import os\n"),
    spelling("@_exported import os", "@_exported import os\n"),
    spelling("@testable import os", "@testable import os\n"),
    spelling("an attribute with arguments", "@_spi(Reader) import os\n"),
    spelling("an attribute on its own line", "@_spi(Reader)\ninternal import os\n"),
    spelling("an attribute and an access level", "@preconcurrency internal import os\n"),
    spelling("import struct os.Logger", "import struct os.Logger\n"),
    spelling("import func os.os_log", "import func os.os_log\n"),
    spelling("an os submodule", "import os.signpost\n"),
    spelling("spaces and tabs", "import  \t os\n"),
    spelling("a line break inside the import", "import\nos\n"),
    spelling("a block comment before it", "/* note */ import os\n"),
    spelling("a block comment inside it", "import /* note */ os\n"),
    spelling("a block comment after the access level", "internal /* note */ import os\n"),
    spelling("a trailing line comment", "import os // note\n"),
    spelling("a backticked module name", "import `os`\n"),
    spelling("a second import after a semicolon", "import Foundation; import os\n"),
    spelling("an import under #if DEBUG", "#if DEBUG\nimport os\n#endif\n"),
    spelling("an import in an indented #if", "    #if DEBUG\n    import OSLog\n    #endif\n", "OSLog"),
    spelling("an import under #elseif", "#if canImport(Nothing)\n#elseif DEBUG\nimport os\n#else\nimport Foundation\n#endif\n"),
    spelling("an import under #else", "#if canImport(UIKit)\nimport UIKit\n#else\nimport os\n#endif\n"),
    spelling("an import under a plain directive with a line comment",
             "#if canImport(A) && !os(macOS) || compiler(>=5.9) // note\nimport os\n#endif // note\n"),
    spelling("an import under directives with Windows line ends", "#if DEBUG\r\nimport os\r\n#endif\r\n"),
    spelling("an import under directives with carriage-return line ends", "#if DEBUG\rimport os\r#endif\r"),
    directive("directives after a block comment", "/* note */ #if DEBUG\nimport os\n/* note */ #endif\n"),
    directive("a directive named in a comment before an import", "/* #if */ import os /*\n*/\n"),
    directive("a directive named in a comment, inside a real #if",
              "#if DEBUG\n/* #endif */ import os /*\n*/\n#endif\n"),
    directive("a directive named in a one-line comment", "/* see the #if note */\nimport os\n// end */\n"),
    directive("a directive named in a comment after code", 'let x = 1 /* #if */\nimport os\nlet s = "*/" // "\n'),
    ImportCase("refuses a sink with a directive named in a comment",
               sink="private import os\n/* for the #if DEBUG tooling */\n@_exported import os\n// end */\n",
               refused=f"{SINK}: error: its imports cannot be read"),
    directive("a directive line that closes a block comment", "/*\n#if x */ import os /*\n*/\n"),
    directive("a directive line whose comment closes a block comment", "/*\n#if x // */ import os /*\n*/\n"),
    directive("a directive with a block comment after it", "#if DEBUG /* note */\nimport Foundation\n#endif\n"),
    directive("a directive whose parentheses do not close", "#if canImport(A\nimport Foundation\n#endif\n"),
    directive("a directive that closes a parenthesis before opening one",
              "#if canImport(A)) && ((B)\nimport Foundation\n#endif\n"),
    directive("a #if inside a string", 'let text = "#if"\n'),
    spelling("MetricKit, which re-exports os", "import MetricKit\n", "MetricKit"),
    spelling("Accelerate, which re-exports os", "import Accelerate\n", "Accelerate"),
    spelling("a module no test has measured", "import OSLogKit\n", "OSLogKit"),
    spelling("Darwin.os, as Darwin, which no test has measured", "import Darwin.os\n", "Darwin"),
    ImportCase("refuses a file whose imports cannot be parsed", probe="func broken( {\n", refused="cannot be read"),
    ImportCase("refuses os in the vendored reader", files={VENDORED: "import os\n"},
               refused=f"{VENDORED}: error: imports os"),
    ImportCase("refuses an Objective-C file beside the Swift", files={"Sources/PayabliSDKCore/Shim.m": "int x;\n"},
               refused="Sources/PayabliSDKCore/Shim.m: error: neither log guard reads .m files"),
    ImportCase("refuses a C file in the vendored reader",
               files={"ThirdParty/PayabliCardReaderCoreSource/Sources/shim.c": "int x;\n"},
               refused="shim.c: error: neither log guard reads .c files"),
    ImportCase("refuses a tree with more Swift files than the ceiling",
               files={f"Sources/PayabliSDKCore/File{index}.swift": "" for index in range(2000)},
               refused="from 1 to 2000 expected"),
    ImportCase("refuses a compiler whose import listing is empty", compiler="an empty import listing",
               refused=f"{SINK}: error: is not shown importing os"),
    ImportCase("refuses os in a second file named like the sink",
               files={"Sources/PayabliSDKPayIn/UnifiedLogSink.swift": "import os\n"},
               refused="Sources/PayabliSDKPayIn/UnifiedLogSink.swift: error: imports os"),
    ImportCase("refuses a sink that re-exports os", sink="@_exported import os\n", refused=f"{SINK}: error: re-exports os"),
    ImportCase("refuses a sink that re-exports anything", sink="@_exported import Foundation\nprivate import os\n",
               refused=f"{SINK}: error: re-exports Foundation"),
    ImportCase("refuses a sink with no import os", sink="import Foundation\n", refused=f"{SINK}: error: has no `import os`"),
    ImportCase("refuses a sink whose imports cannot be parsed", sink="private import os\nfunc broken( {\n",
               refused=f"{SINK}: error: its imports"),
    ImportCase("refuses a tree with no sink", sink=None, refused="the sink is missing"),
    ImportCase("refuses a tree with no Swift file but the sink", probe=None, refused="found 0 Swift files"),
    allowed("import Foundation", "import Foundation\n"),
    allowed("os named in a line comment", "// import os\n"),
    allowed("os named in a block comment", "/* import os */\n"),
    allowed("os named in a doc comment", "/// import os\nlet value = 1\n"),
    allowed("os named in a string", 'let text = "import os"\n'),
    allowed("os named in a multi-line string", 'let text = """\nimport os\n"""\n'),
    allowed("os named in a raw string", 'let text = #"import "os""#\n'),
    allowed("every first-party module",
            "import PayabliSDKCore\nimport PayabliSDKPayIn\n@testable import PayabliSDKTapToPay\n"
            "import PayabliSDKTelemetry\nimport PayabliSDKTestUtils\n"),
    allowed("every measured system module",
            "import Combine\nimport CoreGraphics\nimport CryptoKit\nimport DeviceCheck\nimport Foundation\n"
            "import Network\nimport ProximityReader\nimport Security\nimport SwiftUI\nimport UIKit\n"),
    ImportCase("allows the vendored reader's own imports", files={VENDORED: "import Network\nimport ProximityReader\n"}),
    ImportCase("allows a resource that is not source", files={"Sources/PayabliSDKCore/notes.md": "# note\n"}),
    ImportCase("reads the sink under the older parse format", compiler="the older parse format"),
    ImportCase("refuses a re-export from the sink under the older parse format", compiler="the older parse format",
               sink="@_exported import os\n", refused=f"{SINK}: error: re-exports os"),
    allowed("the vendored reader's conditional import",
            "#if canImport(PayabliCardReaderCore)\n    internal import PayabliCardReaderCore\n#endif\n"),
    allowed("every directive around safe imports",
            "#if canImport(A)\nimport Foundation\n#elseif canImport(B)\nimport UIKit\n#else\nimport SwiftUI\n#endif\n"),
    allowed("a macro whose name starts with if", "let value = #ifPresent(1)\n"),
    ImportCase("allows the sink's private import os", sink="private import os\n"),
    ImportCase("allows the sink's fileprivate import os", sink="fileprivate import os\n"),
    sink_import("its os import is implicitly internal", "import os\n"),
    sink_import("it imports os at internal level", "internal import os\n"),
    sink_import("its private modifier is on another line", "private\nimport os\n"),
    sink_import("a second import of os is internal", "private import os\nimport os.log\n"),
    sink_import("it imports OSLog at internal level", "private import os\nimport OSLog\n"),
]

WRITER_CASES = [
    WriterCase("refuses a print call", 'func f() { print("x") }\n'),
    WriterCase("refuses a print call with a space", 'func f() { print ("x") }\n'),
    WriterCase("refuses a qualified print", 'func f() { Swift.print("x") }\n'),
    WriterCase("refuses a parenthesized print", 'func f() { (print)("x") }\n'),
    WriterCase("refuses a backticked print", 'func f() { `print`("x") }\n'),
    WriterCase("refuses print passed as a value", "func f() { let write = print; _ = write }\n"),
    WriterCase("refuses debugPrint", 'func f() { debugPrint("x") }\n'),
    WriterCase("refuses dump", 'func f() { dump("x") }\n'),
    WriterCase("refuses NSLog", 'func f() { NSLog("x") }\n'),
    WriterCase("refuses NSLogv", 'func f() { NSLogv("x", getVaList([])) }\n'),
    WriterCase("refuses vsyslog", 'func f() { vsyslog(3, "x", getVaList([])) }\n'),
    WriterCase("refuses os_log", 'func f() { os_log("x") }\n'),
    WriterCase("refuses os_signpost", "func f() { _ = os_signpost }\n"),
    WriterCase("refuses Logger", "func f() { _ = Logger() }\n"),
    WriterCase("refuses OSLog", "func f() { _ = OSLog.default }\n"),
    WriterCase("refuses OSSignposter", "func f() { _ = OSSignposter() }\n"),
    WriterCase("refuses mxSignpost", "func f() { _ = mxSignpost }\n"),
    WriterCase("refuses puts", 'func f() { puts("x") }\n'),
    WriterCase("refuses putchar", "func f() { putchar(1) }\n"),
    WriterCase("refuses perror", 'func f() { perror("x") }\n'),
    WriterCase("refuses vprintf", 'func f() { vprintf("x", getVaList([])) }\n'),
    WriterCase("refuses CFShow", "func f() { CFShow(nil) }\n"),
    WriterCase("refuses CFShowStr", "func f() { CFShowStr(nil) }\n"),
    WriterCase("refuses a write to stdout", 'func f() { fputs("x", stdout) }\n'),
    WriterCase("refuses a write to stderr", 'func f() { fputs("x", stderr) }\n'),
    WriterCase("refuses the standard output handle", "func f() { FileHandle.standardOutput.write(Data()) }\n"),
    WriterCase("refuses the standard error handle", "func f() { FileHandle.standardError.write(Data()) }\n"),
    WriterCase("refuses the standard output descriptor", "func f() { _ = write(STDOUT_FILENO, nil, 0) }\n"),
    WriterCase("refuses the standard error descriptor", "func f() { _ = write(STDERR_FILENO, nil, 0) }\n"),
    WriterCase("allows writers named in comments and strings",
               '// print("x") and dump()\nlet text = "NSLog(1)"\n/// `debugPrint()` shows it\nlet value = 1\n', refused=False),
    WriterCase("allows names that contain a writer's name",
               "struct S { func printed() {}; var dumpSize = 1; let blueprint = 1; func reprint() {}; let stdoutLines = 1 }\n"
               "let subsystem = PayabliLogger.subsystem\n", refused=False),
    WriterCase("allows the sink to write", 'func f() { print("x") }\n', path=SINK, refused=False),
    WriterCase("allows a test outside Sources/ to write", 'func f() { print("x") }\n',
               path="Tests/PayabliSDKCoreTests/Probe.swift", refused=False),
    symbol("refuses @_silgen_name", '@_silgen_name("NSLog")\nfunc rawLog(_ format: NSString)\n'),
    symbol("refuses @_extern", '@_extern(c, "puts") func rawPuts(_ text: UnsafePointer<CChar>)\n'),
    symbol("refuses dlsym", 'let handle = dlsym(nil, "NSLog")\n'),
    symbol("refuses dlopen", "let handle = dlopen(nil, 0)\n"),
    symbol("refuses CFBundleGetFunctionPointerForName", "let pointer = CFBundleGetFunctionPointerForName(nil, nil)\n"),
    symbol("refuses CFBundleGetFunctionPointersForNames", "CFBundleGetFunctionPointersForNames(nil, nil, nil)\n"),
    symbol("refuses CFBundleGetDataPointerForName", "let pointer = CFBundleGetDataPointerForName(nil, nil)\n"),
    symbol("refuses CFBundleGetDataPointersForNames", "CFBundleGetDataPointersForNames(nil, nil, nil)\n"),
    symbol("refuses a symbol binding in the sink", '@_silgen_name("NSLog")\nfunc rawLog(_ format: NSString)\n', path=SINK),
    symbol("allows names that contain a binder's name", "let dlsymbolCount = 1\nfunc mydlopen() {}\n", refused=False),
    symbol("allows a test outside Sources/ to bind a symbol", '@_silgen_name("x") func y()\n',
           path="Tests/PayabliSDKCoreTests/Probe.swift", refused=False),
]


def run_check(check: Path, case: ImportCase) -> tuple[bool, str]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "repository"
        (root / "Sources").mkdir(parents=True)
        environment = None
        if case.compiler:
            fake = Path(tmp) / "bin" / "xcrun"
            fake.parent.mkdir()
            fake.write_text(FAKE_XCRUN.format(python=sys.executable, xcrun=XCRUN,
                                              rewrite=FAKE_COMPILERS[case.compiler]), encoding="utf-8")
            fake.chmod(0o755)
            environment = {**os.environ, "PATH": f"{fake.parent}:{os.environ['PATH']}"}
        files = dict(case.files)
        if case.sink is not None:
            files[SINK] = case.sink
        if case.probe is not None:
            files[PROBE] = case.probe
        for name, text in files.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(text, encoding="utf-8")
        run = subprocess.run([sys.executable, str(check), str(root)], capture_output=True, text=True,
                             check=False, timeout=300, env=environment)
    output = run.stdout + run.stderr
    if case.refused is None:
        return run.returncode == 0, output
    return run.returncode == 1 and case.refused in output, output


def run_lint(config: Path, case: WriterCase) -> tuple[bool, str]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        shutil.copy(config, root / ".swiftlint.yml")
        (root / case.path).parent.mkdir(parents=True)
        (root / case.path).write_text(case.source, encoding="utf-8")
        run = subprocess.run(["swiftlint", "lint", "--quiet", case.path], cwd=root, capture_output=True, text=True,
                             check=False, timeout=300)
    output = run.stdout + run.stderr
    if "Violation" not in output and run.returncode not in (0, 2):
        return False, f"swiftlint exited {run.returncode}\n{output}"
    return (f"({case.rule})" in output) == case.refused, output


@lru_cache(maxsize=None)
def unreachable_writers(module: str) -> tuple[frozenset[str], str]:
    """Compile a use of every log writer after `import module`, against the iOS SDK.

    - Parameter module: a module name.
    - Returns: the writers the compiler cannot find, and its output.
    """
    with tempfile.TemporaryDirectory() as tmp:
        probe = Path(tmp) / "probe.swift"
        probe.write_text(f"import {module}\nfunc probe() {{\n" + "".join(f"    _ = {name}\n" for name in LOG_WRITERS) + "}\n",
                         encoding="utf-8")
        run = subprocess.run([XCRUN, "--sdk", "iphonesimulator", "swiftc", "-typecheck", "-target",
                              "arm64-apple-ios16.0-simulator", str(probe)], capture_output=True, text=True,
                             check=False, timeout=300)
    output = run.stdout + run.stderr
    return frozenset(name for name in LOG_WRITERS if f"cannot find '{name}' in scope" in output), output


def system_modules(check: Path) -> set[str]:
    spec = importlib.util.spec_from_file_location("check_log_imports", check)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return set(module.SYSTEM_MODULES)


def producer_jobs(check: Path) -> list[tuple[str, object]]:
    def reaches_none(module: str) -> tuple[bool, str]:
        missing, output = unreachable_writers(module)
        return missing == set(LOG_WRITERS), output

    def reaches(module: str, names: set[str]) -> tuple[bool, str]:
        missing, output = unreachable_writers(module)
        return not (missing & names), output

    jobs = [(f"sdk {module} reaches no log writer", lambda module=module: reaches_none(module))
            for module in sorted(system_modules(check))]
    jobs.append(("sdk control: os reaches Logger, OSLog, OSSignposter, os_log and os_signpost",
                 lambda: reaches("os", set(LOG_WRITERS) - {"mxSignpost"})))
    jobs.append(("sdk control: MetricKit reaches mxSignpost", lambda: reaches("MetricKit", {"mxSignpost"})))
    return jobs


def run_cases(check: Path, config: Path, kinds: tuple[str, ...] = ("check", "lint")) -> list[tuple[str, bool, str]]:
    jobs = []
    if "check" in kinds:
        jobs += [(case.label, lambda case=case: run_check(check, case)) for case in IMPORT_CASES]
        jobs += producer_jobs(check)
    if "lint" in kinds:
        jobs += [(f"lint {case.label}", lambda case=case: run_lint(config, case)) for case in WRITER_CASES]
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda job: job[1](), jobs))
    return [(label, ok, output) for (label, _), (ok, output) in zip(jobs, results)]


WRITER_NAMES = [
    "os_log", "os_signpost", "Logger", "OSLog", "OSSignposter", "NSLog", "NSLogv", "vsyslog", "print", "debugPrint",
    "dump", "puts", "putchar", "perror", "vprintf", "CFShow", "CFShowStr", "stdout", "stderr", "standardOutput",
    "standardError", "STDOUT_FILENO", "STDERR_FILENO", "mxSignpost",
]
SYMBOL_NAMES = [
    "_silgen_name", "_extern", "dlopen", "dlsym", "CFBundleGetFunctionPointerForName",
    "CFBundleGetFunctionPointersForNames", "CFBundleGetDataPointerForName", "CFBundleGetDataPointersForNames",
]


def alternation(names: list[str]) -> str:
    return "regex: '\\b(" + "|".join(names) + ")\\b'"


LINT_REGEX = alternation(WRITER_NAMES)
SYMBOL_REGEX = alternation(SYMBOL_NAMES)
SINK_EXCLUSION = (
    "  unified_log_writer_outside_sink:\n    name: \"Log or console writer outside the sink\"\n    included: '/Sources/'\n"
    "    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\\.swift$'\n"
)
SYMBOL_SCOPE = "  function_bound_by_symbol_name:\n    name: \"Function bound by its symbol name\"\n    included: '/Sources/'\n"

# Each mutation breaks one guarantee of a guard: (guard, the guarantee, the text, its replacement).
MUTATIONS = [
    ("check", "a plain directive line is blanked", '        lines[number - 1] = ""\n', ""),
    ("check", "a directive beside other text is refused, not blanked",
     "        if not plain or not balanced(", "        if False and not balanced("),
    ("check", "a directive beside other text is refused, not kept",
     '            return "", f"line {number} holds', '            continue\n            return "", f"line {number} holds'),
    ("check", "a directive's parentheses must close", ' or not balanced(plain["condition"] or "")', ""),
    ("check", "a close before an open is unbalanced", "        if depth < 0:\n            return False\n", ""),
    ("check", "#if is a directive", 'DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)', 'DIRECTIVE = re.compile(r"#(?:elseif|else|endif)'),
    ("check", "#elseif is a directive", 'DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)', 'DIRECTIVE = re.compile(r"#(?:if|else|endif)'),
    ("check", "#else is a directive", 'DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)', 'DIRECTIVE = re.compile(r"#(?:if|elseif|endif)'),
    ("check", "#endif is a directive", 'DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)', 'DIRECTIVE = re.compile(r"#(?:if|elseif|else)'),
    ("check", "a directive ends at a word boundary", r'#(?:if|elseif|else|endif)\b")', '#(?:if|elseif|else|endif)")'),
    ("check", "a plain #if is blanked", r"#(?:if|elseif)[ \t]*", r"#(?:elseif)[ \t]*"),
    ("check", "a plain #elseif is blanked", r"#(?:if|elseif)[ \t]*", r"#(?:if)[ \t]*"),
    ("check", "a plain #else is blanked", "|#(?:else|endif))", "|#(?:endif))"),
    ("check", "a plain #endif is blanked", "|#(?:else|endif))", "|#(?:else))"),
    ("check", "a condition holds no comment or string delimiter",
     "[A-Za-z0-9_ \\t!&|().,<>=]+?)", "[^\\n]+?)"),
    ("check", "a directive's comment holds no comment or string delimiter", r'(?://[^*\"\\/#]*)?', "(?://.*)?"),
    ("check", "a file whose directives are not plain is refused",
     '    if refusal:\n        return "", refusal\n', ""),
    ("check", "os is a log module", 'LOG_MODULES = {"os", "OSLog"}', 'LOG_MODULES = {"OSLog"}'),
    ("check", "OSLog is a log module", 'LOG_MODULES = {"os", "OSLog"}', 'LOG_MODULES = {"os"}'),
    ("check", "a module outside the list is refused",
     "    if unknown := modules - SYSTEM_MODULES - FIRST_PARTY_MODULES:", "    if unknown := set():"),
    ("check", "a module that re-exports os is not on the list", '    "Combine",', '    "Combine", "MetricKit",'),
    ("check", "first-party modules are allowed", " - SYSTEM_MODULES - FIRST_PARTY_MODULES:", " - SYSTEM_MODULES:"),
    ("check", "the vendored reader is read", 'SCANNED = ("Sources", "ThirdParty")', 'SCANNED = ("Sources",)'),
    ("check", "another language beside the Swift is refused",
     "        if path.suffix in OTHER_LANGUAGES:", "        if False:"),
    ("check", "a file that does not parse is refused",
     '            if errors:\n                print(f"{name}: error: its imports',
     '            if False:\n                print(f"{name}: error: its imports'),
    ("check", "a refused module fails the run",
     '            elif problem := module_problem(listing):\n                print(f"{name}: error: {problem}", file=sys.stderr)\n                failed = True',
     '            elif problem := module_problem(listing):\n                print(f"{name}: error: {problem}", file=sys.stderr)'),
    ("check", "the folders are searched below their top level", '(root / folder).rglob("*")', '(root / folder).glob("*")'),
    ("check", "only the sink is exempt", 'path.suffix == ".swift" and path != sink]', 'path.suffix == ".swift" and path.name != sink.name]'),
    ("check", "the sink is exempt", 'path.suffix == ".swift" and path != sink]', 'path.suffix == ".swift"]'),
    ("check", "the sink is checked",
     "        if problem := sink_problem(sink, Path(scratch)):",
     "        if problem := sink_problem(sink, Path(scratch)) and False:"),
    ("check", "a sink that does not parse is refused",
     '    if errors:\n        return f"its imports', '    if False:\n        return f"its imports'),
    ("check", "the sink must show its import os",
     'if not any(module == "os" for _, module in imports):', "if False:"),
    ("check", "the older parse format is read", """|'(?P<quoted>[^']+)')""", """|'(?P<quoted>[^']+)'(?!))"""),
    ("check", "the compiler's listing must show the sink's os", '    if "os" not in listing.split():', "    if False:"),
    ("check", "a re-export from the sink is refused", 'if "exported" in flags', 'if "exported" in flags and False'),
    ("check", "the sink imports os privately", " and not PRIVATE_OS_IMPORT.fullmatch(line):", " and False:"),
    ("check", "every import of os in the sink is read", "    for match in IMPORT_DECL.finditer(dump):\n        module",
     "    for match in list(IMPORT_DECL.finditer(dump))[:1]:\n        module"),
    ("check", "an OSLog import in the sink is read", 'if module.split(".")[0] in LOG_MODULES and', 'if module == "os" and'),
    ("check", "a private import of os is private", "(?:private|fileprivate)[ \\t]+import", "(?:fileprivate)[ \\t]+import"),
    ("check", "a fileprivate import of os is private", "(?:private|fileprivate)[ \\t]+import", "(?:private)[ \\t]+import"),
    ("check", "the sink's import is read on its own line", "lines[int(start[1]) - 1] if start", "lines[0] if start"),
    ("check", "an empty tree is refused", "if not sources or not sink.is_file() or", "if not sink.is_file() or"),
    ("check", "a missing sink is refused", "if not sources or not sink.is_file() or", "if not sources or"),
    ("check", "the files have a ceiling", " or len(sources) > MAX_FILES:", ":"),
    ("check", "a refusal fails the run", "return 1 if failed else 0", "return 0"),
    ("lint", "a writer's name starts at a word boundary", LINT_REGEX, LINT_REGEX.replace(r"'\b(", "'(")),
    ("lint", "a writer's name ends at a word boundary", LINT_REGEX, LINT_REGEX.replace(r")\b'", ")'")),
    ("lint", "a writer is matched as an identifier, not as text", "    match_kinds: [identifier]\n", ""),
    ("lint", "the rule reads Sources/ only", SINK_EXCLUSION, SINK_EXCLUSION.replace("    included: '/Sources/'\n", "")),
    ("lint", "the sink may write", SINK_EXCLUSION, SINK_EXCLUSION.replace(
        "    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\\.swift$'\n", "")),
    ("lint", "a binder's name starts at a word boundary", SYMBOL_REGEX, SYMBOL_REGEX.replace(r"'\b(", "'(")),
    ("lint", "a binder's name ends at a word boundary", SYMBOL_REGEX, SYMBOL_REGEX.replace(r")\b'", ")'")),
    ("lint", "the binding rule reads Sources/ only", SYMBOL_SCOPE, SYMBOL_SCOPE.replace("    included: '/Sources/'\n", "")),
]
MUTATIONS += [("lint", f"{name} is a writer", LINT_REGEX, alternation([n for n in WRITER_NAMES if n != name]))
              for name in WRITER_NAMES]
MUTATIONS += [("lint", f"{name} binds a symbol", SYMBOL_REGEX, alternation([n for n in SYMBOL_NAMES if n != name]))
              for name in SYMBOL_NAMES]


def mutate() -> bool:
    originals = {"check": CHECK.read_text(encoding="utf-8"), "lint": LINT_CONFIG.read_text(encoding="utf-8")}
    passed = True
    for target, label, anchor, replacement in MUTATIONS:
        source = originals[target]
        if source.count(anchor) != 1 or anchor == replacement:
            print(f"INVALID   {label}: the anchor matches {source.count(anchor)} times or changes nothing")
            passed = False
            continue
        with tempfile.TemporaryDirectory() as tmp:
            check, config = Path(tmp) / CHECK.name, Path(tmp) / LINT_CONFIG.name
            check.write_text(originals["check"], encoding="utf-8")
            config.write_text(originals["lint"], encoding="utf-8")
            mutated = check if target == "check" else config
            mutated.write_text(source.replace(anchor, replacement), encoding="utf-8")
            if target == "check" and subprocess.run([sys.executable, "-m", "py_compile", str(check)],
                                                    check=False, timeout=60).returncode:
                print(f"INVALID   {label}: the mutated check does not compile")
                passed = False
                continue
            flipped = [case for case, ok, _ in run_cases(check, config, (target,)) if not ok]
        print(f"{'caught' if flipped else 'SURVIVED':9} {target}: {label}" + (f": {'; '.join(flipped)}" if flipped else ""))
        passed = passed and bool(flipped)
    return passed


def main() -> int:
    passed = True
    for label, ok, output in run_cases(CHECK, LINT_CONFIG):
        print(f"{'ok' if ok else 'FAIL':5} {label}")
        if not ok:
            print("      " + output.strip().replace("\n", "\n      "))
            passed = False
    repository = subprocess.run([sys.executable, str(CHECK), str(REPO)], capture_output=True, text=True,
                                check=False, timeout=600)
    print(f"{'ok' if repository.returncode == 0 else 'FAIL':5} the repository passes the import check")
    if repository.returncode:
        print(repository.stdout + repository.stderr)
        passed = False
    if passed and "--mutate" in sys.argv[1:]:
        passed = mutate()
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())

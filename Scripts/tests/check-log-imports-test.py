#!/usr/bin/env python3
"""Test the two guards that keep log writers out of everything but the unified-log sink.

  * Scripts/check-log-imports.py, run against fixture trees and against this repository;
  * the `unified_log_writer_outside_sink` rule in .swiftlint.yml, run by SwiftLint against fixture files.

Each refused case must be refused, each allowed case must pass, and so must the repository. `--mutate` then
breaks one line of either guard at a time, in a copy, and fails unless some case changes its verdict, so a
line no case depends on is reported rather than trusted.

    python3 Scripts/tests/check-log-imports-test.py [--mutate]
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

CHECK = Path(__file__).resolve().parents[1] / "check-log-imports.py"
REPO = CHECK.parents[1]
LINT_CONFIG = REPO / ".swiftlint.yml"
WRITER_RULE = "unified_log_writer_outside_sink"
SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
PROBE = "Sources/PayabliSDKCore/Probe.swift"
REFUSED_PROBE = f"{PROBE}: error:"


@dataclass
class ImportCase:
    label: str
    probe: str | None = "import Foundation\n"
    sink: str | None = "import Foundation\nimport os\n"
    files: dict[str, str] = field(default_factory=dict)
    refused: str | None = None


@dataclass
class WriterCase:
    label: str
    source: str
    path: str = PROBE
    refused: bool = True


def spelling(label: str, text: str) -> ImportCase:
    return ImportCase(f"refuses {label}", probe=text, refused=REFUSED_PROBE)


def allowed(label: str, text: str) -> ImportCase:
    return ImportCase(f"allows {label}", probe=text)


IMPORT_CASES = [
    spelling("internal import os", "internal import os\n"),
    spelling("public import OSLog", "public import OSLog\n"),
    spelling("package import os", "package import os\n"),
    spelling("fileprivate import os", "fileprivate import os\n"),
    spelling("private import OSLog", "private import OSLog\n"),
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
    spelling("an import in an indented #if", "    #if DEBUG\n    import OSLog\n    #endif\n"),
    spelling("an import under #elseif", "#if canImport(Nothing)\n#elseif DEBUG\nimport os\n#else\nimport Foundation\n#endif\n"),
    spelling("an import under #else", "#if canImport(UIKit)\nimport UIKit\n#else\nimport os\n#endif\n"),
    spelling("directives after a block comment", "/* note */ #if DEBUG\nimport os\n/* note */ #endif\n"),
    ImportCase("refuses a file whose imports cannot be parsed", probe="func broken( {\n", refused="cannot be read"),
    ImportCase("refuses a #if inside a string, which cannot be flattened", probe='let text = "#if"\n',
               refused="cannot be read"),
    ImportCase("refuses os in a second file named like the sink",
               files={"Sources/PayabliSDKPayIn/UnifiedLogSink.swift": "import os\n"},
               refused="Sources/PayabliSDKPayIn/UnifiedLogSink.swift: error: imports os"),
    ImportCase("refuses a sink that re-exports os", sink="@_exported import os\n", refused=f"{SINK}: error: re-exports os"),
    ImportCase("refuses a sink that re-exports anything", sink="@_exported import Foundation\nimport os\n",
               refused=f"{SINK}: error: re-exports Foundation"),
    ImportCase("refuses a sink with no import os", sink="import Foundation\n", refused=f"{SINK}: error: has no `import os`"),
    ImportCase("refuses a sink whose imports cannot be parsed", sink="import os\nfunc broken( {\n",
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
    allowed("Darwin.os, which reaches no log writer", "import Darwin.os\n"),
    allowed("a module whose name starts with OSLog", "import OSLogKit\n"),
    allowed("the vendored reader's conditional import",
            "#if canImport(PayabliCardReaderCore)\n    internal import PayabliCardReaderCore\n#endif\n"),
    allowed("every directive around safe imports",
            "#if canImport(A)\nimport Foundation\n#elseif canImport(B)\nimport UIKit\n#else\nimport SwiftUI\n#endif\n"),
    allowed("a macro whose name starts with if", "let value = #ifPresent(1)\n"),
    ImportCase("allows the sink's own import os", sink="import os\n"),
    ImportCase("allows the sink importing os at internal level", sink="internal import os\n"),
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
    WriterCase("allows writers named in comments and strings",
               '// print("x") and dump()\nlet text = "NSLog(1)"\n/// `debugPrint()` shows it\nlet value = 1\n', refused=False),
    WriterCase("allows names that contain a writer's name",
               "struct S { func printed() {}; var dumpSize = 1; let blueprint = 1; func reprint() {} }\n", refused=False),
    WriterCase("allows the sink to write", 'func f() { print("x") }\n', path=SINK, refused=False),
    WriterCase("allows a test outside Sources/ to write", 'func f() { print("x") }\n',
               path="Tests/PayabliSDKCoreTests/Probe.swift", refused=False),
]


def run_check(check: Path, case: ImportCase) -> tuple[bool, str]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "Sources").mkdir()
        files = dict(case.files)
        if case.sink is not None:
            files[SINK] = case.sink
        if case.probe is not None:
            files[PROBE] = case.probe
        for name, text in files.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(text, encoding="utf-8")
        run = subprocess.run([sys.executable, str(check), str(root)], capture_output=True, text=True,
                             check=False, timeout=300)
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
    return (f"({WRITER_RULE})" in output) == case.refused, output


def run_cases(check: Path, config: Path) -> list[tuple[str, bool, str]]:
    jobs = [(case.label, lambda case=case: run_check(check, case)) for case in IMPORT_CASES]
    jobs += [(f"lint {case.label}", lambda case=case: run_lint(config, case)) for case in WRITER_CASES]
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda job: job[1](), jobs))
    return [(label, ok, output) for (label, _), (ok, output) in zip(jobs, results)]


LINT_REGEX = r"regex: '\b(os_log|NSLogv?|vsyslog|print|debugPrint|dump)\b'"
SINK_EXCLUSION = (
    "  unified_log_writer_outside_sink:\n    name: \"Unified log writer outside the sink\"\n    included: '/Sources/'\n"
    "    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\\.swift$'\n"
)

# Each mutation breaks one line of a guard: (guard, what the line guarantees, the line, its replacement).
MUTATIONS = [
    ("check", "every #if branch is made active",
     'flattened.write_text(DIRECTIVE.sub("", source.read_text(encoding="utf-8")), encoding="utf-8")',
     'flattened.write_text(source.read_text(encoding="utf-8"), encoding="utf-8")'),
    ("check", "a directive is found after a comment on its line",
     'DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)\\b.*")',
     'DIRECTIVE = re.compile(r"^[ \\t]*#(?:if|elseif|else|endif)\\b.*", re.MULTILINE)'),
    ("check", "#if is flattened", "#(?:if|elseif|else|endif)", "#(?:elseif|else|endif)"),
    ("check", "#elseif is flattened", "#(?:if|elseif|else|endif)", "#(?:if|else|endif)"),
    ("check", "#else is flattened", "#(?:if|elseif|else|endif)", "#(?:if|elseif|endif)"),
    ("check", "#endif is flattened", "#(?:if|elseif|else|endif)", "#(?:if|elseif|else)"),
    ("check", "a directive ends at a word boundary", r"endif)\b.*", "endif).*"),
    ("check", "os is a log module", 'LOG_MODULES = {"os", "OSLog"}', 'LOG_MODULES = {"OSLog"}'),
    ("check", "OSLog is a log module", 'LOG_MODULES = {"os", "OSLog"}', 'LOG_MODULES = {"os"}'),
    ("check", "a file that does not parse is refused",
     '            if errors:\n                print(f"{name}: error: its imports',
     '            if False:\n                print(f"{name}: error: its imports'),
    ("check", "a log import fails the run",
     'PayabliLogMessage.", file=sys.stderr)\n                failed = True',
     'PayabliLogMessage.", file=sys.stderr)'),
    ("check", "Sources/ is searched below its top level",
     '(root / "Sources").rglob("*.swift")', '(root / "Sources").glob("*.swift")'),
    ("check", "only the sink is exempt", "if path != sink)", "if path.name != sink.name)"),
    ("check", "the sink is exempt", "if path != sink)", ")"),
    ("check", "the sink is checked",
     "        if problem := sink_problem(sink, Path(scratch)):",
     "        if problem := sink_problem(sink, Path(scratch)) and False:"),
    ("check", "a sink that does not parse is refused",
     '    if errors:\n        return f"its imports', '    if False:\n        return f"its imports'),
    ("check", "the sink must show its import os",
     'if not any(module == "os" for _, module in imports):', "if False:"),
    ("check", "a re-export from the sink is refused", 'if "exported" in flags', 'if "exported" in flags and False'),
    ("check", "an empty tree is refused", "if not sources or not sink.is_file():", "if not sink.is_file():"),
    ("check", "a missing sink is refused", "if not sources or not sink.is_file():", "if not sources:"),
    ("check", "a refusal fails the run", "return 1 if failed else 0", "return 0"),
    ("lint", "os_log is a writer", LINT_REGEX, LINT_REGEX.replace("os_log|", "")),
    ("lint", "NSLog is a writer", LINT_REGEX, LINT_REGEX.replace("NSLogv?|", "NSLogv|")),
    ("lint", "NSLogv is a writer", LINT_REGEX, LINT_REGEX.replace("NSLogv?|", "NSLog|")),
    ("lint", "vsyslog is a writer", LINT_REGEX, LINT_REGEX.replace("vsyslog|", "")),
    ("lint", "print is a writer", LINT_REGEX, LINT_REGEX.replace("|print|", "|")),
    ("lint", "debugPrint is a writer", LINT_REGEX, LINT_REGEX.replace("debugPrint|", "")),
    ("lint", "dump is a writer", LINT_REGEX, LINT_REGEX.replace("|dump)", ")")),
    ("lint", "a writer's name starts at a word boundary", LINT_REGEX, LINT_REGEX.replace(r"'\b(", "'(")),
    ("lint", "a writer's name ends at a word boundary", LINT_REGEX, LINT_REGEX.replace(r")\b'", ")'")),
    ("lint", "a writer is matched as an identifier, not as text", "    match_kinds: [identifier]\n", ""),
    ("lint", "the rule reads Sources/ only", SINK_EXCLUSION, SINK_EXCLUSION.replace("    included: '/Sources/'\n", "")),
    ("lint", "the sink may write", SINK_EXCLUSION, SINK_EXCLUSION.replace(
        "    excluded: '/Sources/PayabliSDKCore/Logging/UnifiedLogSink\\.swift$'\n", "")),
]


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
                                                    check=False).returncode:
                print(f"INVALID   {label}: the mutated check does not compile")
                passed = False
                continue
            flipped = [case for case, ok, _ in run_cases(check, config) if not ok]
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

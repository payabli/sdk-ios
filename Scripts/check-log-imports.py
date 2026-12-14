#!/usr/bin/env python3
"""Fail when anything but the unified-log sink can reach the `os` log writers.

`Logger`, `os_log`, `OSLog` and `OSSignposter` are reachable through an import of `os`, of one of its
submodules, of `OSLog`, or of a module that re-exports one of them. So every Swift file under Sources/ and
ThirdParty/ may import only the modules named below, and the tests compile each system one against the iOS
SDK to show it reaches no log writer. The compiler parses each file and lists its imports, so no attribute,
access level, import kind, comment or line break hides one. Every `#if` branch is made active first, because
the compiler reads only the branches the current build selects.

The checks:
  * no Swift file but the sink imports a module outside the list, `os` and `OSLog` included;
  * the sink imports `os`, the compiler's listing shows it, and the sink re-exports nothing;
  * the sink imports `os` privately, so the compiler refuses any declaration in it that hands out an `os` type;
  * no source in a language the compiler listing does not read sits beside them.

    python3 Scripts/check-log-imports.py [repository root]
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
from pathlib import Path

SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
SCANNED = ("Sources", "ThirdParty")
MAX_FILES = 2000
LOG_MODULES = {"os", "OSLog"}
# The tests compile each of these against the iOS SDK and fail if one reaches a log writer.
SYSTEM_MODULES = {
    "Combine", "CoreGraphics", "CryptoKit", "DeviceCheck", "Foundation", "Network", "ProximityReader", "Security",
    "SwiftUI", "UIKit",
}
FIRST_PARTY_MODULES = {
    "PayabliCardReaderCore", "PayabliSDKCore", "PayabliSDKPayIn", "PayabliSDKTapToPay", "PayabliSDKTelemetry",
    "PayabliSDKTestUtils",
}
# The languages Swift Package Manager compiles besides Swift.
OTHER_LANGUAGES = {".asm", ".c", ".c++", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".m", ".mm", ".s", ".S"}
DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)\b")
# A condition holds no quote, backslash, slash, star or hash, and a trailing comment no quote, backslash, star,
# slash or hash, so blanking the line cannot open or close a comment, string, regex or interpolation.
PLAIN_DIRECTIVE = re.compile(
    r"[ \t]*(?:#(?:if|elseif)[ \t]*(?P<condition>[A-Za-z0-9_ \t!&|().,<>=]+?)|#(?:else|endif))"
    r"[ \t]*(?://[^*\"\\/#]*)?"
)
PRIVATE_OS_IMPORT = re.compile(r"[ \t]*(?:private|fileprivate)[ \t]+import[ \t]+os[ \t]*")
SOURCE_LINE = re.compile(r"\brange=\[.*:(\d+):\d+ - line:")
# Swift 6 prints `module="os"` and earlier compilers `'os'`; a re-export carries the flag `exported` in both.
IMPORT_DECL = re.compile(
    r"""^\s*\(import_decl\b(?P<flags>[^'"\n]*?)(?:\bmodule="(?P<module>[^"]+)"|'(?P<quoted>[^']+)')""", re.MULTILINE
)


def balanced(condition: str) -> bool:
    """Return whether every parenthesis in `condition` closes one opened before it.

    - Parameter condition: a directive's condition.
    - Returns: true when the parentheses pair up.
    """
    depth = 0
    for character in condition:
        depth += {"(": 1, ")": -1}.get(character, 0)
        if depth < 0:
            return False
    return depth == 0


def flatten(text: str) -> tuple[str, str]:
    """Blank every directive line, so that each `#if` branch is active.

    A line is blanked only when it holds a directive alone, with a plain condition and at most a line comment.
    Any other line naming a directive is refused, because blanking it could hide code and keeping it could
    hide a branch.

    - Parameter text: a Swift file.
    - Returns: the file with its directives blanked, and the refusal, which is empty when every directive is plain.
    """
    lines = text.split("\n")
    for number, line in enumerate(lines, 1):
        if not DIRECTIVE.search(line):
            continue
        plain = PLAIN_DIRECTIVE.fullmatch(line)
        if not plain or not balanced(plain["condition"] or ""):
            return "", f"line {number} holds #if, #elseif, #else or #endif beside other text"
        lines[number - 1] = ""
    return "\n".join(lines), ""


def swift_frontend(source: Path, mode: str, scratch: Path) -> tuple[str, str]:
    """Run the compiler's frontend on `source` with every `#if` branch active.

    - Parameter source: a Swift file.
    - Parameter mode: `-emit-imported-modules` or `-dump-parse`.
    - Parameter scratch: a directory for the flattened copy.
    - Returns: the frontend's output, and its errors, which are empty when the file parses.
    """
    text, refusal = flatten(source.read_text(encoding="utf-8"))
    if refusal:
        return "", refusal
    flattened = scratch / "file.swift"
    flattened.write_text(text, encoding="utf-8")
    run = subprocess.run(
        ["xcrun", "swiftc", "-frontend", mode, str(flattened), "-o", "-"],
        capture_output=True, text=True, check=False, timeout=60,
    )
    errors = (run.stderr.strip() or f"the compiler exited {run.returncode}") if run.returncode else ""
    return run.stdout, errors


def sink_problem(path: Path, scratch: Path) -> str:
    """Return why the sink's imports are refused, or an empty string.

    - Parameter path: the sink.
    - Parameter scratch: a directory for the flattened copy.
    - Returns: the refusal, or "" when the sink imports `os` privately, the listing shows it, and it re-exports
      nothing.
    """
    dump, errors = swift_frontend(path, "-dump-parse", scratch)
    if errors:
        return f"its imports cannot be read with every #if branch active\n{errors}"
    imports = [(match["flags"].split(), match["module"] or match["quoted"]) for match in IMPORT_DECL.finditer(dump)]
    if not any(module == "os" for _, module in imports):
        return "has no `import os` in the compiler's parse, so its other imports cannot be trusted to be read"
    listing, _ = swift_frontend(path, "-emit-imported-modules", scratch)
    if "os" not in listing.split():
        return "is not shown importing os by the compiler's listing, so no file's listing can be trusted"
    exported = sorted(module for flags, module in imports if "exported" in flags)
    if exported:
        return f"re-exports {', '.join(exported)}, which hands it to every file that imports this module"
    lines = path.read_text(encoding="utf-8").split("\n")
    for match in IMPORT_DECL.finditer(dump):
        module, start = match["module"] or match["quoted"], SOURCE_LINE.search(match["flags"])
        line = lines[int(start[1]) - 1] if start else ""
        if module.split(".")[0] in LOG_MODULES and not PRIVATE_OS_IMPORT.fullmatch(line):
            return ("imports os other than as `private import os` on a line of its own, so a declaration in it could "
                    "hand an os type to the rest of the module")
    return ""


def module_problem(listing: str) -> str:
    """Return why a file's imported modules are refused, or an empty string.

    - Parameter listing: the compiler's list of the modules a file imports.
    - Returns: the refusal, or "" when every module is one this check allows.
    """
    modules = set(listing.split())
    if reached := modules & LOG_MODULES:
        return (f"imports {', '.join(sorted(reached))}. Only {SINK} writes to the unified log; log through "
                "PayabliLogger with a PayabliLogMessage.")
    if unknown := modules - SYSTEM_MODULES - FIRST_PARTY_MODULES:
        return (f"imports {', '.join(sorted(unknown))}, which no test has shown to reach no log writer. Add a "
                "system module to SYSTEM_MODULES and run Scripts/tests/check-log-imports-test.py.")
    return ""


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    sink = root / SINK
    files = sorted(path for folder in SCANNED for path in (root / folder).rglob("*") if path.is_file())
    sources = [path for path in files if path.suffix == ".swift" and path != sink]
    if not sources or not sink.is_file() or len(sources) > MAX_FILES:
        print(f"error: found {len(sources)} Swift files besides the sink, from 1 to {MAX_FILES} expected, and the "
              f"sink {'exists' if sink.is_file() else 'is missing'}", file=sys.stderr)
        return 1

    failed = False
    for path in files:
        if path.suffix in OTHER_LANGUAGES:
            print(f"{path.relative_to(root).as_posix()}: error: neither log guard reads {path.suffix} files",
                  file=sys.stderr)
            failed = True
    with tempfile.TemporaryDirectory() as scratch:
        if problem := sink_problem(sink, Path(scratch)):
            print(f"{SINK}: error: {problem}", file=sys.stderr)
            failed = True
        for path in sources:
            name = path.relative_to(root).as_posix()
            listing, errors = swift_frontend(path, "-emit-imported-modules", Path(scratch))
            if errors:
                print(f"{name}: error: its imports cannot be read with every #if branch active\n{errors}",
                      file=sys.stderr)
                failed = True
            elif problem := module_problem(listing):
                print(f"{name}: error: {problem}", file=sys.stderr)
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

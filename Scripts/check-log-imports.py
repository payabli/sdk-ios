#!/usr/bin/env python3
"""Fail when anything but the unified-log sink can reach the `os` log writers.

`Logger`, `os_log`, `OSLog` and `OSSignposter` are reachable only through an import of `os`, one of its
submodules, or `OSLog`. The compiler parses each file and lists its imports, so no attribute, access
level, import kind, comment or line break hides one. Every `#if` branch is made active first, because the
compiler reads only the branches the current build selects.

Two checks:
  * no Swift file under Sources/ but the sink imports `os` or `OSLog`;
  * the sink imports `os` and re-exports nothing, so no other file reaches `os` through it.

    python3 Scripts/check-log-imports.py [repository root]
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
from pathlib import Path

SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"
LOG_MODULES = {"os", "OSLog"}
DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)\b.*")
# Swift 6 prints `module="os"` and earlier compilers `'os'`; a re-export carries the flag `exported` in both.
IMPORT_DECL = re.compile(
    r"""^\s*\(import_decl\b(?P<flags>[^'"\n]*?)(?:\bmodule="(?P<module>[^"]+)"|'(?P<quoted>[^']+)')""", re.MULTILINE
)


def swift_frontend(source: Path, mode: str, scratch: Path) -> tuple[str, str]:
    """Run the compiler's frontend on `source` with every `#if` branch active.

    - Parameter source: a Swift file.
    - Parameter mode: `-emit-imported-modules` or `-dump-parse`.
    - Parameter scratch: a directory for the flattened copy.
    - Returns: the frontend's output, and its errors, which are empty when the file parses.
    """
    flattened = scratch / "file.swift"
    flattened.write_text(DIRECTIVE.sub("", source.read_text(encoding="utf-8")), encoding="utf-8")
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
    - Returns: the refusal, or "" when the sink imports `os` and re-exports nothing.
    """
    dump, errors = swift_frontend(path, "-dump-parse", scratch)
    if errors:
        return f"its imports cannot be read with every #if branch active\n{errors}"
    imports = [(match["flags"].split(), match["module"] or match["quoted"]) for match in IMPORT_DECL.finditer(dump)]
    if not any(module == "os" for _, module in imports):
        return "has no `import os` in the compiler's parse, so its other imports cannot be trusted to be read"
    exported = sorted(module for flags, module in imports if "exported" in flags)
    return f"re-exports {', '.join(exported)}, which hands it to every file that imports this module" if exported else ""


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    sink = root / SINK
    sources = sorted(path for path in (root / "Sources").rglob("*.swift") if path != sink)
    if not sources or not sink.is_file():
        print(f"error: found {len(sources)} Swift files under Sources/ besides the sink, and the sink "
              f"{'exists' if sink.is_file() else 'is missing'}", file=sys.stderr)
        return 1

    failed = False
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
            elif reached := LOG_MODULES & set(listing.split()):
                print(f"{name}: error: imports {', '.join(sorted(reached))}. Only {SINK} writes to the unified "
                      "log; log through PayabliLogger with a PayabliLogMessage.", file=sys.stderr)
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Test the `os_log_privacy_outside_sink` rule in .swiftlint.yml: it names a `.public` privacy anywhere in
`Sources/` but the sink, in each spelling, and nothing else.

Each case lints one file at its path in a copy of the configuration. With `--mutate`, each edit below breaks the
rule and needs a case to fail.

    python3 Scripts/tests/public-privacy-rule-test.py [--mutate]
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

CONFIG = Path(__file__).resolve().parents[2] / ".swiftlint.yml"
RULE = "os_log_privacy_outside_sink"
SOURCE = "Sources/PayabliSDKPayIn/Probe.swift"
SINK = "Sources/PayabliSDKCore/Logging/UnifiedLogSink.swift"


@dataclass(frozen=True)
class Case:
    label: str
    text: str
    path: str = SOURCE
    refused: bool = True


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

# (what it proves, text in the rule, its replacement)
MUTATIONS = [
    ("the rule reads Sources/ only", "    included: '/Sources/'\n    excluded: '/Sources/PayabliSDKCore",
     "    excluded: '/Sources/PayabliSDKCore"),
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
]


def lint(config: str, case: Case) -> tuple[bool, str]:
    """Lint one case's file with `config` and return whether the rule answered as the case expects.

    - Parameter config: the text of .swiftlint.yml.
    - Parameter case: the file, its path and the expected answer.
    - Returns: whether the answer was right, and SwiftLint's output.
    """
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / ".swiftlint.yml").write_text(config, encoding="utf-8")
        (root / case.path).parent.mkdir(parents=True)
        (root / case.path).write_text(case.text, encoding="utf-8")
        run = subprocess.run(["swiftlint", "lint", "--quiet", "--only-rule", RULE, case.path], cwd=root,
                             capture_output=True, text=True, check=False, timeout=300)
    output = run.stdout + run.stderr
    if run.returncode not in (0, 2):
        return False, f"swiftlint exited {run.returncode}\n{output}"
    return (f"({RULE})" in output) == case.refused, output


def run_cases(config: str) -> list[tuple[Case, bool, str]]:
    with ThreadPoolExecutor(max_workers=8) as pool:
        return list(pool.map(lambda case: (case, *lint(config, case)), CASES))


def main() -> int:
    config = CONFIG.read_text(encoding="utf-8")
    failed = [(case, output) for case, ok, output in run_cases(config) if not ok]
    for case, output in failed:
        print(f"FAIL {case.label}\n{output}")
    if failed:
        return 1
    print(f"{len(CASES)} cases passed")
    if "--mutate" not in sys.argv[1:]:
        return 0
    survived = 0
    for proof, old, new in MUTATIONS:
        if config.count(old) != 1:
            print(f"MUTATION NOT APPLIED {proof}: the rule no longer contains {old!r}")
            survived += 1
            continue
        if all(ok for _, ok, _ in run_cases(config.replace(old, new))):
            print(f"SURVIVED {proof}: no case noticed")
            survived += 1
    print(f"{len(MUTATIONS) - survived} of {len(MUTATIONS)} mutations caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())

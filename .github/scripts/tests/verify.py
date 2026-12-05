#!/usr/bin/env python3
"""Drive the nightly collector and poster against synthetic inputs, and assert what each must do.

Two halves, exercised two different ways, and neither is arbitrary.

The **collector** runs as a subprocess inside a synthetic git repository. It globs for source files, resolves
paths against its own repository root and shells out to `xcrun`, and none of that is exercised by importing
it: an in-process test would run against this repository's real tree and its real history, which changes
under the test. The `xcrun` it finds is a stub on PATH that reads JSON fixtures out of the fake result
bundle, so the subprocess call, the argument shape, the JSON decode and the failure paths are all real. That
also lets the harness run on a machine with no Xcode, which is what the CI job has.

The **poster** runs in-process against a fake Slack on loopback. It posts twice and the second call depends
on the first one's `ts`, so a stub that returns canned values without being a server would not exercise the
contract that matters. The same server answers the GitHub compare endpoints, which is how the last-green
range is driven.

Every check is named and printed. A run that asserts nothing fails, because a harness that quietly examines
nothing looks exactly like one that passes.

    python3 .github/scripts/tests/verify.py

Environment:
    NIGHTLY_ONLY        one of HALVES, or `both` for every family (the default)
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPTS = REPO_ROOT / ".github" / "scripts"
COLLECTOR = SCRIPTS / "nightly_report.py"
POSTER = SCRIPTS / "nightly_slack.py"
NIGHTLY_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "nightly.yml"
SCRIPTS_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "scripts.yml"
CI_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "ci.yml"
RELEASE_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "release.yml"
REPORT_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "nightly-report.yml"
INTERFACE_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "public-interface.yml"
SOURCE_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "source-branch.yml"
REPORTS_WORKFLOW = REPO_ROOT / ".github" / "workflows" / "pr-reports.yml"
HARDWARE_LIST = REPO_ROOT / ".github" / "hardware-only-tests.txt"
VERSION_SOURCE = "Sources/PayabliSDKCore/PayabliSDKCore.swift"
GATE_SCRIPT = REPO_ROOT / ".github" / "scripts" / "release-version.sh"

HALVES = ("collector", "poster", "workflows", "helper", "release", "both")

# What GitHub accepts as a workflow file, quoting its own documentation: "You can give the workflow
# file any name you like, but you must use `.yml` or `.yaml` as the file name extension." One copy,
# because a second one is how a scan comes to see a different set of files from its neighbour.
WORKFLOW_SUFFIXES = (".yml", ".yaml")
ONLY = os.environ.get("NIGHTLY_ONLY", "both")
# No global or system configuration, so a developer's signing or tagging settings cannot change a fixture.
GIT_ISOLATED = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                "GIT_COMMITTER_EMAIL": "t@t"}

PASS: list[str] = []
FAIL: list[tuple[str, str]] = []


def check(label: str, condition: bool, detail: object = "") -> None:
    if condition:
        PASS.append(label)
    else:
        FAIL.append((label, str(detail)[:400]))


# --------------------------------------------------------------------------------------------------
# The stub `xcrun`, and the fixtures it reads.
#
# A fake bundle is a directory holding `summary.json`, `tests.json` and `xccov.json`. Omitting one is how the
# harness produces a bundle that cannot be read, which the collector must treat as missing evidence rather
# than as an empty suite.
# --------------------------------------------------------------------------------------------------

XCRUN_STUB = '''#!/usr/bin/env python3
import json, sys
from pathlib import Path

args = sys.argv[1:]
if not args:
    sys.exit(2)

tool = args[0]
path = None
for index, arg in enumerate(args):
    if arg == "--path" and index + 1 < len(args):
        path = Path(args[index + 1])
if tool == "xccov":
    # xccov takes the bundle as a trailing positional rather than behind --path.
    path = Path(args[-1])

if path is None or not path.is_dir():
    sys.exit(1)

if tool == "xcresulttool":
    wanted = "summary" if "summary" in args else "tests"
    fixture = path / f"{wanted}.json"
elif tool == "xccov":
    fixture = path / "xccov.json"
else:
    sys.exit(2)

if not fixture.is_file():
    sys.exit(1)
sys.stdout.write(fixture.read_text())
'''


def write_bundle(root: Path, name: str, *, summary: dict | None, tests: dict | None,
                 xccov: dict | None) -> Path:
    bundle = root / name
    bundle.mkdir(parents=True, exist_ok=True)
    for filename, payload in (("summary.json", summary), ("tests.json", tests), ("xccov.json", xccov)):
        if payload is not None:
            (bundle / filename).write_text(json.dumps(payload), encoding="utf-8")
    return bundle


def case(name: str, result: str, messages: list[str] | None = None) -> dict:
    node: dict = {"nodeType": "Test Case", "name": name, "result": result}
    if messages:
        node["children"] = [{"nodeType": "Failure Message", "name": m} for m in messages]
    return node


def tests_tree(bundle_name: str, suites: dict[str, list[dict]]) -> dict:
    return {
        "testNodes": [
            {
                "nodeType": "Test Plan",
                "name": "PayabliSDK-Package",
                "children": [
                    {
                        "nodeType": "Unit test bundle",
                        "name": bundle_name,
                        "children": [
                            {"nodeType": "Test Suite", "name": suite, "children": cases}
                            for suite, cases in suites.items()
                        ],
                    }
                ],
            }
        ]
    }


def summary_json(total: int, passed: int, failed: int, skipped: int) -> dict:
    return {
        "result": "Failed" if failed else "Passed",
        "totalTestCount": total,
        "passedTests": passed,
        "failedTests": failed,
        "skippedTests": skipped,
        "expectedFailures": 0,
        "testFailures": [],
    }


def xccov_json(targets: list[tuple[str, int, int]]) -> dict:
    return {
        "targets": [
            {
                "name": name,
                "executableLines": executable,
                "coveredLines": covered,
                "lineCoverage": (covered / executable) if executable else 0,
            }
            for name, executable, covered in targets
        ]
    }


# --------------------------------------------------------------------------------------------------
# The synthetic repository.
# --------------------------------------------------------------------------------------------------

def git(repo: Path, *args: str) -> str:
    result = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, timeout=30, check=True)
    return result.stdout.strip()


def build_repo(root: Path) -> Path:
    """A repository with the collector, a few Swift files, and a history to attribute against."""
    repo = root / "repo"
    (repo / ".github" / "scripts").mkdir(parents=True)
    shutil.copy(COLLECTOR, repo / ".github" / "scripts" / "nightly_report.py")

    (repo / "Sources" / "PayabliSDKCore" / "Public").mkdir(parents=True)
    (repo / "Tests" / "PayabliSDKCoreTests").mkdir(parents=True)
    (repo / "Example" / "PayabliDemo" / "FlowTests").mkdir(parents=True)

    (repo / "Sources" / "PayabliSDKCore" / "Public" / "Widget.swift").write_text("// widget\n")
    (repo / "Tests" / "PayabliSDKCoreTests" / "WidgetTests.swift").write_text("// widget tests\n")
    # The same type name in two places, so the lookup has to refuse rather than pick one.
    (repo / "Tests" / "PayabliSDKCoreTests" / "AmbiguousTests.swift").write_text("// a\n")
    (repo / "Example" / "PayabliDemo" / "FlowTests" / "AmbiguousTests.swift").write_text("// b\n")
    (repo / "Tests" / "PayabliSDKObjCTests").mkdir(parents=True)
    (repo / "Tests" / "PayabliSDKObjCTests" / "GadgetTests.m").write_text("// gadget tests\n")

    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "user.email", "harness@example.invalid")
    git(repo, "config", "user.name", "Harness Author")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "the commit that touched everything")
    return repo


def run_collector(repo: Path, bin_dir: Path, env_extra: dict[str, str], facts_name: str = "facts.json",
                  args: list[str] | None = None) -> tuple[int, str, dict | None, str, str]:
    """Run the collector as a subprocess. Returns (exit, stderr, facts, github_output, step_summary)."""
    facts_path = repo / facts_name
    output_path = repo / "github_output.txt"
    summary_path = repo / "step_summary.md"
    for path in (facts_path, output_path, summary_path):
        if path.exists():
            path.unlink()

    env = {
        "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}",
        "HOME": str(repo),
        "GITHUB_OUTPUT": str(output_path),
        "GITHUB_STEP_SUMMARY": str(summary_path),
        "PLATFORM": "iOS",
        "GITHUB_REPOSITORY": "payabli/sdk-ios",
        **env_extra,
    }
    argv = [sys.executable, str(repo / ".github" / "scripts" / "nightly_report.py")]
    argv += args if args is not None else [str(facts_path)]
    result = subprocess.run(argv, cwd=repo, capture_output=True, text=True, timeout=120, check=False, env=env)
    facts = None
    if facts_path.is_file():
        try:
            facts = json.loads(facts_path.read_text())
        except json.JSONDecodeError:
            facts = None
    return (
        result.returncode,
        result.stderr,
        facts,
        output_path.read_text() if output_path.is_file() else "",
        summary_path.read_text() if summary_path.is_file() else "",
    )


ALL_GREEN_STEPS = {
    "SDK_OUTCOME": "success",
    "FLOW_OUTCOME": "success",
    "APP_BUILD_OUTCOME": "success",
    "DEVICE_COMPILE_OUTCOME": "success",
    "LIVE_BUNDLES_OUTCOME": "success",
    "BACKGROUND_OUTCOME": "success",
    "XCFRAMEWORK_OUTCOME": "success",
}


def test_collector() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        bin_dir = root / "bin"
        bin_dir.mkdir()
        stub = bin_dir / "xcrun"
        stub.write_text(XCRUN_STUB)
        stub.chmod(0o755)

        repo = build_repo(root)

        healthy_cov = xccov_json([
            ("PayabliSDKCore", 100, 80),
            ("PayabliSDKPayIn", 0, 0),
            ("PayabliSDKTapToPay", 50, 25),
            # PayabliSDKTelemetry deliberately absent, so the missing state is exercised.
        ])

        sdk_green = write_bundle(
            repo, "SDKTests.xcresult",
            summary=summary_json(3, 3, 0, 0),
            tests=tests_tree("PayabliSDKCoreTests", {"WidgetTests": [case("testOne()", "Passed")]}),
            xccov=healthy_cov,
        )
        flow_green = write_bundle(
            repo, "DemoFlowTests.xcresult",
            summary=summary_json(2, 2, 0, 0),
            tests=tests_tree("PayabliDemoFlowTests", {"StepTests": [case("testStep()", "Passed")]}),
            xccov=xccov_json([]),
        )
        base = {"SDK_RESULTS": str(sdk_green), "FLOW_RESULTS": str(flow_green)}

        # C1 --------------------------------------------------------------------------------------
        code, err, facts, output, _ = run_collector(repo, bin_dir, {**ALL_GREEN_STEPS, **base})
        check("C1 a clean run is green", code == 0 and facts and facts["verdict"] == "green", (code, err))
        check("C1b the verdict reaches GITHUB_OUTPUT", "verdict=green" in output, output)
        check("C1c the schema is the one the poster accepts", facts and facts["schema"] == 4, facts)

        # C2 --------------------------------------------------------------------------------------
        sdk_failed = write_bundle(
            repo, "Failed.xcresult",
            summary=summary_json(5, 3, 1, 1),
            tests=tests_tree("PayabliSDKCoreTests", {
                "WidgetTests": [
                    case("testOne()", "Passed"),
                    case("testTwo()", "Failed", ["WidgetTests.swift:5: XCTAssertEqual failed: nope",
                                                 "a second recorded failure"]),
                    case("testThree()", "Skipped", ["Test skipped - needs hardware"]),
                ],
            }),
            xccov=healthy_cov,
        )
        code, err, facts, output, summary = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(sdk_failed)}
        )
        check("C2 a failed test is red", facts and facts["verdict"] == "red", facts)
        check("C2b the verdict reaches GITHUB_OUTPUT as red", "verdict=red" in output, output)
        check("C3 a skipped test is not reported as a failure",
              facts and len(facts["failures"]) == 1, facts and facts["failures"])
        check("C3b the failure names its class and case",
              at((facts or {}).get("failures") or [], 0).get("label") == "WidgetTests > testTwo()", facts)
        check("C4 passed is derived rather than read, and the skip is named",
              at((facts or {}).get("suites") or [], 0).get("label") == "1 failed, 3 passed, 1 skipped / 5 tests",
              at((facts or {}).get("suites") or [], 0))
        check("C5 the trace is absent from the facts",
              "trace" not in at((facts or {}).get("failures") or [], 0),
              at((facts or {}).get("failures") or [], 0))
        check("C6 every recorded message reaches the job summary",
              "a second recorded failure" in summary, summary[:400])

        # C6b -------------------------------------------------------------------------------------
        # A skip is red on its own. Green posts nothing, so a run whose only anomaly is a newly skipping
        # test would say nothing at all, which is the regression the tier convention exists to expose.
        skipped_only = write_bundle(
            repo, "SkippedOnly.xcresult",
            summary=summary_json(4, 3, 0, 1),
            tests=tests_tree("PayabliSDKCoreTests", {
                "WidgetTests": [
                    case("testOne()", "Passed"),
                    case("testTwo()", "Skipped", ["Test skipped - needs a device"]),
                ],
            }),
            xccov=healthy_cov,
        )
        _, _, facts, output, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(skipped_only)}
        )
        check("C6b a run whose only anomaly is a skip is red",
              facts and facts["verdict"] == "red", facts and facts["suites"])
        check("C6c and the suite line says how many skipped",
              "1 skipped" in at((facts or {}).get("suites") or [], 0).get("label", ""),
              at((facts or {}).get("suites") or [], 0))
        check("C6d while the skip is not listed as a failure",
              facts and facts["failures"] == [], facts and facts["failures"])

        # C7 --------------------------------------------------------------------------------------
        silent = write_bundle(repo, "Silent.xcresult", summary=summary_json(0, 0, 0, 0),
                              tests=tests_tree("PayabliSDKCoreTests", {}), xccov=healthy_cov)
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(silent)}
        )
        check("C7 a suite that ran and wrote no tests is red", facts and facts["verdict"] == "red", facts)
        check("C7b and says so rather than claiming a pass",
              at((facts or {}).get("suites") or [], 0).get("label") == "no results written",
              at((facts or {}).get("suites") or [], 0))

        # C8 --------------------------------------------------------------------------------------
        unreadable = write_bundle(repo, "Unreadable.xcresult", summary=None, tests=None, xccov=None)
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(unreadable)}
        )
        check("C8 a bundle that cannot be read is red", facts and facts["verdict"] == "red", facts)

        # C9 --------------------------------------------------------------------------------------
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_OUTCOME": "failure"}
        )
        check("C9 a failed step is red", facts and facts["verdict"] == "red", facts)
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_OUTCOME": "skipped"}
        )
        check("C10 a skipped step is red, since none of them skips on purpose",
              facts and facts["verdict"] == "red", facts)
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_OUTCOME": "unknown"}
        )
        check("C10b an unknown step outcome is red", facts and facts["verdict"] == "red", facts)

        # C11 -------------------------------------------------------------------------------------
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "XCFRAMEWORK_OUTCOME": "failure"}
        )
        check("C11 a failed build is red", facts and facts["verdict"] == "red", facts)
        check("C11b and the build line names which one failed",
              at((facts or {}).get("suites") or [], 2).get("label") == "XCFramework failed, 4 built",
              at((facts or {}).get("suites") or [], 2))
        _, _, facts, _, _ = run_collector(repo, bin_dir, {**ALL_GREEN_STEPS, **base})
        check("C11c a clean build line says so without counting",
              at((facts or {}).get("suites") or [], 2).get("label") == "all built",
              at((facts or {}).get("suites") or [], 2))

        # C12 -------------------------------------------------------------------------------------
        attributed = write_bundle(
            repo, "Attributed.xcresult",
            summary=summary_json(1, 0, 1, 0),
            tests=tests_tree("PayabliSDKCoreTests", {
                "WidgetTests": [case("testTwo()", "Failed", ["boom"])],
            }),
            xccov=healthy_cov,
        )
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(attributed)}
        )
        culprits = at((facts or {}).get("failures") or [], 0).get("culprits") or []
        whats = sorted(c["what"] for c in culprits)
        check("C12 the failing test and the type it names are both attributed",
              whats == ["Widget", "test"], culprits)
        check("C12b the author travels with the commit",
              all(c.get("author") == "Harness Author" for c in culprits), culprits)

        ambiguous = write_bundle(
            repo, "Ambiguous.xcresult",
            summary=summary_json(1, 0, 1, 0),
            tests=tests_tree("PayabliSDKCoreTests", {
                "AmbiguousTests": [case("testTwo()", "Failed", ["boom"])],
            }),
            xccov=healthy_cov,
        )
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(ambiguous)}
        )
        check("C13 a type name that resolves to two files is attributed to neither",
              at((facts or {}).get("failures") or [], 0).get("culprits") == [],
              at((facts or {}).get("failures") or [], 0))

        objc = write_bundle(
            repo, "ObjC.xcresult",
            summary=summary_json(1, 0, 1, 0),
            tests=tests_tree("PayabliSDKObjCTests", {
                "GadgetTests": [case("testTwo", "Failed", ["boom"])],
            }),
            xccov=healthy_cov,
        )
        _, _, facts, _, _ = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(objc)}
        )
        culprits = at((facts or {}).get("failures") or [], 0).get("culprits") or []
        check("C13b an Objective-C suite's failure is attributed to its .m file",
              [c["what"] for c in culprits] == ["test"], culprits)

        # C14 -------------------------------------------------------------------------------------
        _, _, facts, _, _ = run_collector(repo, bin_dir, {**ALL_GREEN_STEPS, **base})
        rows = {m["module"]: m["state"]
                for m in (at((facts or {}).get("coverage") or [], 0).get("modules") or [])}
        check("C14 a measured module carries a percentage", rows.get("PayabliSDKCore") == "measured", rows)
        check("C14b a module with no executable lines is empty, not zero per cent",
              rows.get("PayabliSDKPayIn") == "empty", rows)
        check("C14c a module absent from the report is missing, not empty",
              rows.get("PayabliSDKTelemetry") == "missing", rows)
        check("C14d every module is named on every night",
              len(rows) == 4, rows)

        # C15 -------------------------------------------------------------------------------------
        escaping = write_bundle(
            repo, "Escaping.xcresult",
            summary=summary_json(1, 0, 1, 0),
            tests=tests_tree("PayabliSDKCoreTests", {
                "WidgetTests": [case("testTwo()", "Failed", ["</pre><script>alert(1)</script>"])],
            }),
            xccov=healthy_cov,
        )
        _, _, _, _, summary = run_collector(
            repo, bin_dir, {**ALL_GREEN_STEPS, **base, "SDK_RESULTS": str(escaping)}
        )
        check("C15 failure text cannot close the summary's own element",
              "</pre><script>" not in summary and "&lt;/pre&gt;" in summary, summary[:300])

        # C16 -------------------------------------------------------------------------------------
        code, _, _, _, _ = run_collector(repo, bin_dir, {**ALL_GREEN_STEPS, **base}, args=[])
        check("C16 the wrong argument count exits 2", code == 2, code)

        # C17 -------------------------------------------------------------------------------------
        # A run with no results at all, which is what a job that died before the tests looks like.
        _, _, facts, _, _ = run_collector(
            repo, bin_dir,
            {**ALL_GREEN_STEPS, "SDK_RESULTS": str(repo / "nope.xcresult"),
             "FLOW_RESULTS": str(repo / "nope.xcresult")},
        )
        check("C17 no bundles at all is red", facts and facts["verdict"] == "red", facts)


# --------------------------------------------------------------------------------------------------
# The fake Slack, and the poster half.
# --------------------------------------------------------------------------------------------------

class FakeHandler(BaseHTTPRequestHandler):
    def log_message(self, *args) -> None:  # noqa: D102 - silence the default stderr logging
        pass

    def _reply(self, payload: dict, status: int = 200) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler's naming
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length).decode("utf-8") if length else "{}"
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            payload = {}
        method = self.path.rsplit("/", 1)[-1]
        server = self.server
        server.calls.append((method, payload, dict(self.headers)))
        self._reply(server.responses.get(method, {"ok": True, "ts": "111.222"}))

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        # The compare endpoint carries both shas in the path, so it is keyed by name rather than by its
        # last segment the way the others are.
        method = "compare" if "/compare/" in path else path.rsplit("/", 1)[-1]
        server = self.server
        server.calls.append((method, {"query": self.path}, dict(self.headers)))
        if method in server.responses:
            self._reply(server.responses[method])
            return
        self._reply({"ok": True})


class FakeSlack(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self) -> None:
        super().__init__(("127.0.0.1", 0), FakeHandler)
        self.calls: list[tuple[str, dict, dict]] = []
        self.responses: dict[str, dict] = {}

    @property
    def base(self) -> str:
        return f"http://127.0.0.1:{self.server_address[1]}"


def facts_fixture(verdict: str = "green", failures: list[dict] | None = None,
                  platform: str = "iOS") -> dict:
    return {
        "schema": 4,
        "verdict": verdict,
        "platform": platform,
        "suites": [
            {"name": "SDK", "label": "all 3 passed"},
            {"name": "Sample app", "label": "all 2 passed"},
            {"name": "Builds", "label": "all built"},
        ],
        "coverage": [{
            "label": "line",
            "modules": [
                {"module": "PayabliSDKCore", "percent": 80.0, "state": "measured"},
                {"module": "PayabliSDKTapToPay", "percent": None, "state": "empty"},
                {"module": "PayabliSDKTelemetry", "percent": None, "state": "missing"},
            ],
        }],
        "failures": failures or [],
    }


def failure_fixture(label: str = "WidgetTests > testTwo()", detail: str = "boom",
                    culprits: list[dict] | None = None) -> dict:
    return {
        "suite": label.split(" > ")[0],
        "case": label.split(" > ")[-1],
        "label": label,
        "detail": detail,
        "kind": "failure",
        "culprits": culprits if culprits is not None else [
            {"sha": "abc1234", "author": "Someone", "email": "s@example.invalid",
             "subject": "a change", "what": "test"},
        ],
    }


def run_poster(poster, server: FakeSlack, facts: dict | None, env_extra: dict[str, str],
               tmp: Path, raw: str | None = None) -> int:
    """Run the poster's main() with the environment a real report job has.

    `raw` writes the facts file verbatim, which is how a payload that is not valid facts gets driven
    through the same path. It cannot be done by writing the file and calling main() directly: the
    environment is restored below on the way out, so a later direct call has no credentials and returns
    at that guard before reading the file.
    """
    facts_path = tmp / "facts.json"
    if raw is not None:
        facts_path.write_text(raw, encoding="utf-8")
    elif facts is None:
        if facts_path.exists():
            facts_path.unlink()
    else:
        facts_path.write_text(json.dumps(facts), encoding="utf-8")

    saved = dict(os.environ)
    os.environ.update({
        "SLACK_BOT_TOKEN": "xoxb-harness",
        "SLACK_CHANNEL_ID": "C123",
        "GITHUB_SERVER_URL": "https://github.test",
        "GITHUB_REPOSITORY": "payabli/sdk-ios",
        "GITHUB_RUN_ID": "999",
        "GITHUB_SHA": "0123456789abcdef",
        "GITHUB_REF_NAME": "main",
        "GITHUB_API_URL": server.base,
        "PLATFORM": "iOS",
        **env_extra,
    })
    server.calls.clear()
    try:
        return _call_main(poster, facts_path)
    finally:
        os.environ.clear()
        os.environ.update(saved)


def _call_main(poster, facts_path: Path) -> int:
    argv = sys.argv
    sys.argv = ["nightly_slack.py", str(facts_path)]
    try:
        return poster.main()
    finally:
        sys.argv = argv


def posted(server: FakeSlack, method: str) -> list[dict]:
    return [payload for name, payload, _ in server.calls if name == method]


# Reading a message the poster did not send must fail a check, never raise. A harness that dies part way
# prints no FAIL line and no summary, which on a terminal reads exactly like one that passed, and every
# check after the exception silently does not run.
def at(items: list, index: int) -> dict:
    return items[index] if -len(items) <= index < len(items) else {}


def block_text(message: dict, index: int = 0) -> str:
    block = at(message.get("blocks") or [], index)
    return (block.get("text") or {}).get("text") or ""


def headline(server: FakeSlack) -> str:
    return block_text(at(posted(server, "chat.postMessage"), 0))


def position(order: list[str], name: str) -> int:
    """Where a call appears, or -1 when it never happened. `list.index` raises, which is not a failure."""
    return order.index(name) if name in order else -1


def test_poster() -> None:
    sys.path.insert(0, str(SCRIPTS))
    import nightly_slack as poster  # noqa: PLC0415 - deliberately imported after the path is set

    server = FakeSlack()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    poster.SLACK_API = server.base

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)

        # P1 --------------------------------------------------------------------------------------
        server.responses = {
            "chat.scheduleMessage": {"ok": True, "scheduled_message_id": "Q1"},
            "chat.scheduledMessages.list": {"ok": True, "scheduled_messages": []},
        }
        code = run_poster(poster, server, facts_fixture("green"), {"LIVENESS_OWNER": "true"}, root)
        check("P1 a green scheduled run posts nothing", not posted(server, "chat.postMessage"),
              server.calls)
        check("P1b and arms the liveness alarm", len(posted(server, "chat.scheduleMessage")) == 1,
              server.calls)
        check("P1c and exits zero", code == 0, code)
        armed = at(posted(server, "chat.scheduleMessage"), 0)
        check("P1d the alarm carries the platform-scoped marker",
              "nightly-liveness:iOS" in armed.get("text", ""), armed.get("text"))
        check("P1e the marker is not the other platform's, and neither contains the other",
              "nightly-liveness:Android" not in armed.get("text", "")
              and "nightly-liveness:iOS" not in "nightly-liveness:Android"
              and "nightly-liveness:Android" not in "nightly-liveness:iOS",
              armed.get("text"))
        check("P1f the alarm is not scheduled with metadata, which would stop it posting",
              "metadata" not in armed, sorted(armed))

        # P2 --------------------------------------------------------------------------------------
        code = run_poster(poster, server, facts_fixture("green"), {"LIVENESS_OWNER": "false"}, root)
        check("P2 a green dispatch posts nothing", not posted(server, "chat.postMessage"), server.calls)
        check("P2b and does not vouch for the schedule",
              not posted(server, "chat.scheduleMessage"), server.calls)

        # P3 --------------------------------------------------------------------------------------
        server.responses = {"chat.scheduleMessage": {"ok": False, "error": "invalid_channel"}}
        run_poster(poster, server, facts_fixture("green"), {"LIVENESS_OWNER": "true"}, root)
        check("P3 a green run whose alarm could not be armed posts the summary anyway",
              len(posted(server, "chat.postMessage")) == 1, server.calls)

        # P4 --------------------------------------------------------------------------------------
        server.responses = {
            "chat.postMessage": {"ok": True, "ts": "111.222"},
            "chat.scheduleMessage": {"ok": True, "scheduled_message_id": "Q2"},
            "chat.scheduledMessages.list": {"ok": True, "scheduled_messages": []},
        }
        run_poster(poster, server, facts_fixture("red", [failure_fixture()]),
                   {"LIVENESS_OWNER": "true"}, root)
        messages = posted(server, "chat.postMessage")
        check("P4 a red run posts a summary and a threaded reply", len(messages) == 2, server.calls)
        check("P4b the reply is threaded to the summary",
              at(messages, 1).get("thread_ts") == "111.222", at(messages, 1))
        check("P4c the summary headline names the platform and the verdict",
              "iOS · Nightly failed" in block_text(at(messages, 0)), at(messages, 0))
        check("P4d the thread labels the attribution a heuristic",
              "heuristic" in block_text(at(messages, 1)), at(messages, 1))

        # P5 --------------------------------------------------------------------------------------
        run_poster(
            poster, server,
            facts_fixture("red", [failure_fixture(label="<!channel> > testTwo()", detail="<!here> boom")]),
            {"LIVENESS_OWNER": "true"}, root,
        )
        rendered = json.dumps(posted(server, "chat.postMessage"))
        check("P5 a Slack control sequence in a test name cannot reach the channel",
              "<!channel>" not in rendered and "&lt;!channel&gt;" in rendered, rendered[:400])
        check("P5b nor in a failure message", "<!here>" not in rendered, rendered[:400])

        # P5c -------------------------------------------------------------------------------------
        # The failure message is never rendered, whatever it says. XCTest quotes both operands of a
        # mismatch, and the suites here assert over card numbers, CVVs, expiries, cardholder names and
        # ACH account numbers, so a rendered message would copy those into Slack storage.
        leaky = failure_fixture(
            detail='XCTAssertEqual failed: ("4111111111111111") is not equal to ("4242424242424242")',
        )
        run_poster(poster, server, facts_fixture("red", [leaky]), {"LIVENESS_OWNER": "true"}, root)
        rendered = json.dumps(posted(server, "chat.postMessage"))
        check("P5c a failed payment assertion cannot copy its operands into Slack",
              "4111111111111111" not in rendered and "XCTAssertEqual" not in rendered, rendered[:400])
        # The label is escaped on the way in, so `>` reaches the block as `&gt;`. Asserting the raw form
        # would fail against correct output, which is the shape of check that gets "fixed" by weakening it.
        check("P5d the test that failed is still named, with a link to the message",
              "WidgetTests &gt; testTwo()" in rendered and "failure message" in rendered, rendered[:400])

        # P5e -------------------------------------------------------------------------------------
        # The report runs from `workflow_run`, so GITHUB_RUN_ID is this report rather than the nightly.
        # It cannot be corrected by an env block, because GitHub refuses to overwrite a GITHUB_ default,
        # so the values arrive under their own names and these assert they are the ones used.
        run_poster(poster, server, facts_fixture("red", [failure_fixture()]),
                   {"LIVENESS_OWNER": "true", "NIGHTLY_RUN_ID": "4242",
                    "NIGHTLY_SHA": "abcdef1234567890", "NIGHTLY_REF_NAME": "main"}, root)
        rendered = json.dumps(posted(server, "chat.postMessage"))
        check("P5e the report links to the run it describes, not to the run it is executing in",
              "/actions/runs/4242" in rendered and "/actions/runs/999" not in rendered, rendered[:400])
        check("P5f and to the commit that was tested",
              "/commit/abcdef1" in rendered, rendered[:400])

        # P6 --------------------------------------------------------------------------------------
        tampered = facts_fixture("red", [failure_fixture()])
        tampered["run"] = {"url": "https://evil.test|x><!channel>"}
        run_poster(poster, server, tampered, {"LIVENESS_OWNER": "true"}, root)
        rendered = json.dumps(posted(server, "chat.postMessage"))
        check("P6 the run link is rebuilt from the environment, never read from the facts",
              "evil.test" not in rendered and "https://github.test/payabli/sdk-ios/actions/runs/999" in rendered,
              rendered[:400])

        # P7 --------------------------------------------------------------------------------------
        run_poster(poster, server, facts_fixture("green"),
                   {"LIVENESS_OWNER": "true", "NIGHTLY_JOB_RESULT": "failure"}, root)
        text = headline(server)
        check("P7 collected green over a failed job reports red", "Nightly failed" in text, text[:200])
        check("P7b and says which to believe", "Believe the run" in text, text[:400])

        # P8 --------------------------------------------------------------------------------------
        run_poster(poster, server, None, {"NIGHTLY_JOB_RESULT": "success"}, root)
        text = headline(server)
        check("P8 a lost report over a passing job is a warning, not an alarm",
              ":warning:" in text and "Nightly · no report" in text, text[:200])

        run_poster(poster, server, None, {"NIGHTLY_JOB_RESULT": "failure"}, root)
        text = headline(server)
        check("P9 a dead test job is an alarm", ":red_circle:" in text, text[:200])

        # P10 -------------------------------------------------------------------------------------
        stale = facts_fixture("red", [failure_fixture()])
        stale["schema"] = 3
        run_poster(poster, server, stale, {"NIGHTLY_JOB_RESULT": "failure"}, root)
        text = headline(server)
        check("P10 an unrecognised schema falls back rather than half-rendering",
              "Nightly · no report" in text, text[:200])

        # Through run_poster, so the credentials are set. Called directly it returned at the credential
        # guard without ever reading the file, so the root-object check it names was never reached:
        # measured, zero Slack calls. Asserting the fallback was posted is what makes it load-bearing.
        # Caught rather than allowed to propagate, because "never raises" is the assertion. Letting it
        # escape kills the harness before it prints anything, which reads like a pass and takes every
        # later check with it. The broad except is the check, not a swallowed defect.
        raised: Exception | None = None
        code = None
        try:
            code = run_poster(poster, server, None, {"NIGHTLY_JOB_RESULT": "failure"}, root, raw="[]")
        except Exception as error:  # noqa: BLE001 - see above
            raised = error
        check("P11 a facts file that is not an object never raises",
              raised is None and code == 0, raised if raised else code)
        check("P11b and falls back to the no-report message rather than saying nothing",
              "Nightly · no report" in headline(server), headline(server)[:200])

        # P12 -------------------------------------------------------------------------------------
        server.responses = {
            "chat.postMessage": {"ok": True, "ts": "111.222"},
            "chat.scheduleMessage": {"ok": True, "scheduled_message_id": "NEW"},
            "chat.scheduledMessages.list": {
                "ok": True,
                "scheduled_messages": [
                    {"id": "OLD", "post_at": 1, "text": "[nightly-liveness:iOS] old"},
                    {"id": "NEWER", "post_at": 10 ** 12, "text": "[nightly-liveness:iOS] newer"},
                    {"id": "ANDROID", "post_at": 1, "text": "[nightly-liveness:Android] theirs"},
                    {"id": "OTHER", "post_at": 1, "text": "someone else's message"},
                ],
            },
        }
        run_poster(poster, server, facts_fixture("green"), {"LIVENESS_OWNER": "true"}, root)
        order = [name for name, _, _ in server.calls]
        deleted = {p.get("scheduled_message_id") for p in posted(server, "chat.deleteScheduledMessage")}
        armed_at = position(order, "chat.scheduleMessage")
        swept_at = position(order, "chat.scheduledMessages.list")
        check("P12 the new alarm is armed before the old one is cancelled",
              armed_at >= 0 and swept_at >= 0 and armed_at < swept_at, order)
        check("P13 only a strictly older alarm of this platform is cancelled",
              deleted == {"OLD"}, deleted)

        # P14 -------------------------------------------------------------------------------------
        server.responses = {
            "chat.postMessage": {"ok": True, "ts": "111.222"},
            "chat.scheduleMessage": {"ok": True, "scheduled_message_id": "Q9"},
            "chat.scheduledMessages.list": {"ok": True, "scheduled_messages": []},
            # The last-green lookup: this run, then the workflow's runs, then the compare.
            "999": {"workflow_id": 77},
            "runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]},
        }
        old = {"sha": "abc1234", "author": "Someone", "email": "s@example.invalid",
               "subject": "old work", "what": "test"}
        since = {"base": "fffffff", "head": "0123456", "url": "https://github.test/c",
                 "count": 2, "shas": ["9" * 40, "8" * 40]}
        blocks = poster.thread_blocks(facts_fixture("red", [failure_fixture(culprits=[old])]), since)
        text = blocks[0]["text"]["text"]
        check("P14 a commit that predates the last green run is not named as a culprit",
              "unchanged since the last green nightly" in text and "Someone" not in text, text[:400])

        inside = {**old, "sha": "9999999"}
        blocks = poster.thread_blocks(facts_fixture("red", [failure_fixture(culprits=[inside])]), since)
        text = blocks[0]["text"]["text"]
        check("P14b a commit inside the range is named", "last touched by" in text, text[:400])

        blocks = poster.thread_blocks(facts_fixture("red", [failure_fixture(culprits=[old])]), None)
        text = blocks[0]["text"]["text"]
        check("P14c an unknown range names the commit rather than clearing it",
              "last touched by" in text, text[:400])

        check("P14d an empty range is not the same as an unknown one",
              poster.landed_before_last_green(old, {"shas": []}) is True
              and poster.landed_before_last_green(old, {"shas": None}) is False,
              "")

        # P19 -------------------------------------------------------------------------------------
        # The last-green lookup, driven through the fake Actions API rather than hand-built. Every branch
        # below decides whether a commit is named as a culprit, and each was previously reachable only in
        # production: nothing set GITHUB_TOKEN, so the function returned at its first guard and the fake's
        # responses were never consumed.
        head = "0123456789abcdef"

        def lookup(responses: dict, token: str = "gh-harness") -> dict | None:
            server.responses = {"999": {"workflow_id": 77}, **responses}
            saved = dict(os.environ)
            os.environ.update({
                "GITHUB_TOKEN": token,
                "GITHUB_REPOSITORY": "payabli/sdk-ios",
                "GITHUB_RUN_ID": "999",
                "GITHUB_SHA": head,
                "GITHUB_REF_NAME": "main",
                "GITHUB_SERVER_URL": "https://github.test",
                "GITHUB_API_URL": server.base,
            })
            if not token:
                os.environ.pop("GITHUB_TOKEN", None)
            server.calls.clear()
            try:
                return poster.commits_since_last_green()
            finally:
                os.environ.clear()
                os.environ.update(saved)

        got = lookup({"runs": {"workflow_runs": [{"id": 1, "head_sha": head}]}})
        check("P19 a re-run of the commit that went green is an empty range, not an unknown one",
              got is not None and got.get("empty") is True and got.get("shas") == [], got)

        # The lookup starts from a run id to find the workflow whose history it should read. Started from
        # the reporting run it would read that workflow instead, whose runs are `continue-on-error` and so
        # almost always succeed: every culprit would be measured against a baseline that says nothing
        # about whether the suite was green.
        saved_env = dict(os.environ)
        os.environ.update({"NIGHTLY_RUN_ID": "4242", "NIGHTLY_SHA": head, "NIGHTLY_REF_NAME": "main"})
        server.responses = {"4242": {"workflow_id": 77},
                            "runs": {"workflow_runs": [{"id": 1, "head_sha": head}]}}
        os.environ.update({
            "GITHUB_TOKEN": "gh-harness", "GITHUB_REPOSITORY": "payabli/sdk-ios",
            "GITHUB_RUN_ID": "999", "GITHUB_SHA": "f" * 40, "GITHUB_REF_NAME": "other",
            "GITHUB_API_URL": server.base, "GITHUB_SERVER_URL": "https://github.test",
        })
        server.calls.clear()
        got = poster.commits_since_last_green()
        asked = [payload.get("query", "") for name, payload, _ in server.calls if name == "4242"]
        os.environ.clear()
        os.environ.update(saved_env)
        check("P19b the last-green lookup starts from the run being reported on",
              got is not None and asked, (got, [name for name, _, _ in server.calls]))

        got = lookup({
            "runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]},
            "compare": {"status": "ahead", "total_commits": 2,
                        "commits": [{"sha": "9" * 40}, {"sha": "8" * 40}]},
        })
        check("P20 an ahead range carries its count and every sha in it",
              got is not None and got.get("count") == 2 and len(got.get("shas") or []) == 2, got)

        got = lookup({
            "runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]},
            "compare": {"status": "behind", "total_commits": 0, "commits": []},
        })
        check("P21 a checkout behind the baseline is an empty range",
              got is not None and got.get("empty") is True, got)

        got = lookup({
            "runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]},
            "compare": {"status": "diverged", "total_commits": 5, "commits": []},
        })
        check("P22 rewritten history is unknown rather than empty, so nobody is cleared", got is None, got)

        got = lookup({
            "runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]},
            # total_commits counts the whole range while the array pages at 250, so a short list is a
            # truncated one and every absence from it means nothing.
            "compare": {"status": "ahead", "total_commits": 300, "commits": [{"sha": "9" * 40}]},
        })
        check("P23 a truncated compare yields no sha list rather than a partial one",
              got is not None and got.get("shas") is None, got)

        got = lookup({"runs": {"workflow_runs": []}})
        check("P24 no previous success on this branch is unknown rather than empty", got is None, got)

        got = lookup({"runs": {"workflow_runs": [{"id": 1, "head_sha": "f" * 40}]}}, token="")
        check("P25 without a token the range is unknown and nothing is looked up",
              got is None and not server.calls, (got, len(server.calls)))

        # P15 -------------------------------------------------------------------------------------
        # Long through the parts that are still rendered. The failure message is no longer one of them,
        # so padding `detail` would leave the trim loop with nothing to trim and the check would pass
        # without reaching the behaviour it names.
        many = [
            failure_fixture(
                label=f"Suite{i}WithAVeryLongNameThatFillsTheBlock > test{i}()",
                culprits=[{"sha": f"abc{i:04}", "author": "Someone", "email": "s@example.invalid",
                           "subject": "a commit subject long enough to fill the block " * 3,
                           "what": "test"}],
            )
            for i in range(20)
        ]
        blocks = poster.thread_blocks(facts_fixture("red", many), None)
        text = blocks[0]["text"]["text"]
        check("P15 an over-long failure list is trimmed to whole entries",
              len(text) <= poster.SLACK_BLOCK_LIMIT, len(text))
        check("P15b and always says how many are missing", "further failure(s) not listed" in text,
              text[-200:])

        # P16 -------------------------------------------------------------------------------------
        run_poster(poster, server, facts_fixture("red", []), {"LIVENESS_OWNER": "true"}, root)
        check("P16 a red run with no failures posts no thread",
              len(posted(server, "chat.postMessage")) == 1, server.calls)

        # P17 -------------------------------------------------------------------------------------
        saved = dict(os.environ)
        os.environ.pop("SLACK_BOT_TOKEN", None)
        os.environ.pop("SLACK_CHANNEL_ID", None)
        server.calls.clear()
        code = _call_main(poster, root / "facts.json")
        os.environ.clear()
        os.environ.update(saved)
        check("P17 no credentials posts nothing and still exits zero",
              code == 0 and not server.calls, (code, server.calls))

        # P18 -------------------------------------------------------------------------------------
        check("P18 the wrong argument count exits 2", _bad_args(poster) == 2, "")

    server.shutdown()


def _bad_args(poster) -> int:
    argv = sys.argv
    sys.argv = ["nightly_slack.py"]
    try:
        return poster.main()
    finally:
        sys.argv = argv


# --------------------------------------------------------------------------------------------------
# The workflows themselves.
# --------------------------------------------------------------------------------------------------

# A workflow tests the package scheme if it invokes `xcodebuild test` against it. Both halves are matched
# on a normalised copy of the file rather than as literal substrings, because a run step is shell and the
# same command has several correct spellings: `xcodebuild test` split across a line continuation,
# `-scheme PayabliSDK-Package`, `-scheme 'PayabliSDK-Package'` or `-scheme=PayabliSDK-Package`. Matching
# only the spelling the current files happen to use is what makes "every automated tier" quietly untrue,
# since a new workflow written any other legal way is simply not seen.
TESTS_PACKAGE_SCHEME = re.compile(
    r"xcodebuild\s+(?:[-\w=:.,/\"']+\s+)*?test\b", re.S
)
NAMES_PACKAGE_SCHEME = re.compile(
    r"-scheme[\s=]+['\"]?PayabliSDK-Package['\"]?"
)


def normalise_shell(text: str) -> str:
    """Join shell line continuations so a command split over several lines reads as one."""
    return re.sub(r"\\\s*\n\s*", " ", text)


def package_test_steps(workflow: dict) -> list[tuple[str, str]]:
    """Every `run` step in a parsed workflow that invokes the package scheme, as (job, script).

    Per step rather than per file, because a workflow's steps are separate commands and the exclusions
    have to be on the one that runs the tests. Reading the file as one string let a single guarded step
    vouch for every other package-test invocation beside it.
    """
    steps = []
    for job_name, job in (workflow.get("jobs") or {}).items():
        for step in (job or {}).get("steps") or []:
            script = step.get("run")
            if not isinstance(script, str):
                continue
            joined = normalise_shell(script)
            if TESTS_PACKAGE_SCHEME.search(joined) and NAMES_PACKAGE_SCHEME.search(joined):
                steps.append((job_name, script))
    return steps


def discover_tiers(workflow_dir: Path) -> list[tuple[str, str]]:
    """Every workflow in a directory that tests the package scheme, found by content rather than by name.

    Both extensions GitHub accepts, quoting its own documentation: "You can give the workflow file any
    name you like, but you must use `.yml` or `.yaml` as the file name extension." Scanning one of them
    would let a tier added under the other bypass every check that reads this list, and silently: the new
    workflow would run its tests with no exclusions while the checks reported the invariant holding.

    The returned text is the file as written, not the normalised copy, because the checks that read it
    assert on what a person would see in the file.
    """
    tiers = []
    for path in sorted(workflow_dir.iterdir()):
        if not path.is_file() or path.suffix not in WORKFLOW_SUFFIXES:
            continue
        text = path.read_text()
        joined = normalise_shell(text)
        if TESTS_PACKAGE_SCHEME.search(joined) and NAMES_PACKAGE_SCHEME.search(joined):
            tiers.append((path.name, text))
    return tiers


def test_workflows() -> None:
    import yaml  # noqa: PLC0415 - only this half needs it, and the job asserts it is present

    nightly = yaml.safe_load(NIGHTLY_WORKFLOW.read_text())
    scripts = yaml.safe_load(SCRIPTS_WORKFLOW.read_text())
    nightly_text = NIGHTLY_WORKFLOW.read_text()

    # Every workflow in the directory, discovered rather than listed here. A named list would have to be
    # extended by whoever adds the next workflow that tests this scheme, and the one that was missed was
    # release.yml, which tests and then tags.
    tiers = discover_tiers(REPO_ROOT / ".github" / "workflows")
    check("W12a every automated tier that tests the package scheme is accounted for",
          {name for name, _ in tiers} >= {"nightly.yml", "ci.yml", "release.yml"},
          sorted(name for name, _ in tiers))

    # Driven against a synthetic directory, because this repository has no `.yaml` workflow and writes the
    # command one way, so the check would otherwise pass whatever the discovery matched.
    with tempfile.TemporaryDirectory() as probe_dir:
        probe = Path(probe_dir)
        tests_package = "        run: xcodebuild test -scheme PayabliSDK-Package\n"
        (probe / "named-yml.yml").write_text(tests_package, encoding="utf-8")
        (probe / "named-yaml.yaml").write_text(tests_package, encoding="utf-8")
        # The spellings a person could reasonably write, each of which runs the same tests.
        (probe / "quoted.yml").write_text(
            "        run: xcodebuild test -scheme 'PayabliSDK-Package'\n", encoding="utf-8")
        (probe / "equals.yml").write_text(
            "        run: xcodebuild test -scheme=PayabliSDK-Package\n", encoding="utf-8")
        (probe / "multiline.yml").write_text(
            "        run: |\n"
            "          xcodebuild \\\n"
            "            test \\\n"
            '            -scheme "PayabliSDK-Package" \\\n'
            "            -quiet\n",
            encoding="utf-8")
        (probe / "not-a-tier.yml").write_text("        run: echo nothing\n", encoding="utf-8")
        # Builds it, does not test it. `release.yml` builds frameworks from the same scheme elsewhere.
        (probe / "builds-only.yml").write_text(
            "        run: xcodebuild build -scheme PayabliSDK-Package\n", encoding="utf-8")
        (probe / "notes.md").write_text(tests_package, encoding="utf-8")
        found = {name for name, _ in discover_tiers(probe)}
        check("W12g a tier is discovered under either extension GitHub accepts",
              {"named-yml.yml", "named-yaml.yaml"} <= found, sorted(found))
        check("W12h and however the command is legally spelled",
              {"quoted.yml", "equals.yml", "multiline.yml"} <= found, sorted(found))
        check("W12i while a workflow that only builds the scheme is not a test tier",
              "builds-only.yml" not in found and "not-a-tier.yml" not in found
              and "notes.md" not in found, sorted(found))

    # PyYAML resolves the bare key `on` to the boolean True, which is the one YAML 1.1 quirk this file hits.
    triggers = nightly.get("on", nightly.get(True)) or {}
    check("W1 the nightly never runs on a push or a pull request",
          "push" not in triggers and "pull_request" not in triggers, sorted(triggers))
    check("W2 the nightly runs on a schedule and by hand",
          "schedule" in triggers and "workflow_dispatch" in triggers, sorted(triggers))

    jobs = nightly.get("jobs") or {}

    # Which workflows name the Slack token, across the whole directory rather than inside one file. The
    # question is not which job holds it but which *definitions* GitHub reads from a caller-selected ref:
    # `workflow_dispatch` picks one, and the run then executes that ref's copy of the workflow and of
    # every script it invokes, so a branch could rewrite the poster and be handed the credential. Putting
    # the reporting in a second job of the same file does not close that, because the job's steps are
    # still written in the branch's copy.
    workflow_dir = REPO_ROOT / ".github" / "workflows"
    token_holders = {}
    for path in sorted(workflow_dir.iterdir()):
        if not path.is_file() or path.suffix not in WORKFLOW_SUFFIXES:
            continue
        text = path.read_text()
        if "SLACK_BOT_TOKEN" in text:
            token_holders[path.name] = yaml.safe_load(text)

    check("W3 exactly one workflow names the Slack token",
          sorted(token_holders) == ["nightly-report.yml"], sorted(token_holders))
    check("W3b and it is not the workflow that runs the tests",
          "SLACK_BOT_TOKEN" not in nightly_text, "nightly.yml names the Slack token")

    for name, holder in token_holders.items():
        # PyYAML resolves the bare key `on` to True, the one YAML 1.1 quirk these files hit.
        holder_on = holder.get("on", holder.get(True)) or {}
        check(f"W3c {name} is triggered only by events whose definition comes from the default branch",
              "workflow_dispatch" not in holder_on and "pull_request" not in holder_on
              and "pull_request_target" not in holder_on,
              sorted(holder_on))
        check(f"W3d {name} reports on the nightly rather than repeating it",
              "workflow_run" in holder_on
              and "Nightly" in ((holder_on.get("workflow_run") or {}).get("workflows") or []),
              holder_on.get("workflow_run"))

    # A repository secret is readable by any job a same-repository pull request writes, whatever the default
    # branch's workflows do with it. So every secret beyond the run's own token is read inside an environment
    # whose deployment branches are protected ones, and a job naming one outside an environment is refused.
    for path in sorted(workflow_dir.iterdir()):
        if not path.is_file() or path.suffix not in WORKFLOW_SUFFIXES:
            continue
        for job_name, job in (yaml.safe_load(path.read_text()).get("jobs") or {}).items():
            secrets = sorted(set(re.findall(r"secrets\.([A-Za-z0-9_]+)", yaml.safe_dump(job))) - {"GITHUB_TOKEN"})
            if secrets:
                check(f"W22 {path.name} {job_name} reads {', '.join(secrets)} from an environment, not the repository",
                      job.get("environment") in ("ci-protected", "release"), job.get("environment"))

    # Each workflow's token is its own, so none rests on the repository's default or hands a later job a wider
    # one, and each step runs under pipefail, so a failing command piped into another does not pass.
    for path in sorted(workflow_dir.iterdir()):
        if not path.is_file() or path.suffix not in WORKFLOW_SUFFIXES:
            continue
        workflow = yaml.safe_load(path.read_text())
        check(f"W24 {path.name} sets its own token, reading at most the contents",
              workflow.get("permissions") in ({}, {"contents": "read"}), workflow.get("permissions"))
        check(f"W24b {path.name} runs every step in bash with pipefail",
              ((workflow.get("defaults") or {}).get("run") or {}).get("shell") == "bash", workflow.get("defaults"))

    # A tag is moved by whoever owns the action, so another repository's action is named by a full commit,
    # with the version it stands for beside it for Dependabot and the reader.
    action_files = [path for path in sorted(workflow_dir.iterdir()) if path.suffix in WORKFLOW_SUFFIXES]
    action_files += sorted((REPO_ROOT / ".github" / "actions").glob("*/action.yml"))
    for path in action_files:
        for number, line in enumerate(path.read_text().splitlines(), 1):
            found = re.match(r"\s*(?:-\s+)?uses:\s*(\S+)\s*(.*)$", line)
            if not found or found.group(1).startswith(("./", "$")):
                continue
            check(f"W25 {path.name}:{number} names {found.group(1).split('@')[0]} by a full commit and its version",
                  re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}", found.group(1)) is not None
                  and re.fullmatch(r"# v\d+(\.\d+){0,2}", found.group(2)) is not None, line.strip())

    report_workflow = token_holders.get("nightly-report.yml") or {}
    report = (report_workflow.get("jobs") or {}).get("report") or {}
    check("W4 the report job cannot redden a green run",
          report.get("continue-on-error") is True, report.get("continue-on-error"))
    # The exact condition, not a substring of it. A report that ran only on a cancelled nightly would
    # announce no failure and no timeout, which is the one thing it exists to do.
    report_if = str(report.get("if", "")).replace("${{", "").replace("}}", "").strip()
    check("W4b and runs whatever became of the nightly, except when it was cancelled",
          report_if == "github.event.workflow_run.conclusion != 'cancelled'", report.get("if"))
    check("W4c and reads what became of it from the triggering run",
          "github.event.workflow_run.conclusion" in yaml.safe_dump(report),
          "the nightly's conclusion never reaches the poster")

    owner = ""
    for step in report.get("steps") or []:
        owner = ((step.get("env") or {}).get("LIVENESS_OWNER") or owner)
    operands = [part.strip() for part in owner.split("&&")]
    check("W5 the liveness owner requires both conditions rather than either",
          "||" not in owner and len(operands) == 2, owner)
    check("W5b one of them is that the nightly came from the schedule",
          any("workflow_run.event == 'schedule'" in part for part in operands), owner)
    check("W5c the other compares the nightly's branch to the default branch, and not by inequality",
          any("workflow_run.head_branch" in part and "default_branch" in part for part in operands)
          and "!=" not in owner, owner)
    check("W5d and both are read from the triggering run, not from this one",
          "github.event_name" not in owner and "github.ref_name" not in owner, owner)

    # GitHub refuses to overwrite a GITHUB_ default: "You can't overwrite the value of the default
    # environment variables named GITHUB_* and RUNNER_*". An env block that tries is ignored silently, so
    # the report would link to itself and the last-green lookup would read the wrong workflow's history.
    report_env = {}
    for step in report.get("steps") or []:
        report_env.update(step.get("env") or {})
    overwritten = sorted(
        key for key in report_env
        if key.startswith(("GITHUB_", "RUNNER_")) and key not in ("GITHUB_TOKEN",)
    )
    check("W6a the reporting workflow does not try to overwrite a reserved default variable",
          not overwritten, overwritten)
    check("W6b and passes the run it reports on under its own names",
          {"NIGHTLY_RUN_ID", "NIGHTLY_SHA", "NIGHTLY_REF_NAME"} <= set(report_env),
          sorted(report_env))

    test_job = jobs.get("nightly") or {}
    steps = test_job.get("steps") or []
    suites = [s for s in steps if s.get("id") in
              {"sdk", "flow", "app", "device_compile", "bundles", "background", "xcframework"}]
    check("W6 every suite and build carries an id and continues on error",
          len(suites) == 7 and all(s.get("continue-on-error") is True for s in suites),
          [(s.get("id"), s.get("continue-on-error")) for s in suites])
    check("W6b and each one is bounded",
          all(isinstance(s.get("timeout-minutes"), int) for s in suites),
          [(s.get("id"), s.get("timeout-minutes")) for s in suites])

    job_bound = test_job.get("timeout-minutes")
    step_bounds = sum(s.get("timeout-minutes", 0) for s in steps if isinstance(s.get("timeout-minutes"), int))
    check("W7 the job bound is a backstop above the sum of its steps",
          isinstance(job_bound, int) and job_bound > step_bounds, (job_bound, step_bounds))

    gate = next((s for s in steps if "verdict" in str(s.get("run", ""))), None)
    check("W8 the gate reads the collector's verdict", gate is not None, "")
    if gate is not None:
        missing = [s.get("id") for s in suites if f"steps.{s['id']}.outcome" not in gate.get("run", "")]
        check("W8b and every suite and build outcome", not missing, missing)
        check("W8c and runs even after a failure", gate.get("if") == "always()", gate.get("if"))

    collect = next((s for s in steps if s.get("id") == "collect"), None)
    check("W9 the collector runs in the job that holds the results and the history",
          collect is not None and "nightly_report.py" in collect.get("run", ""), collect)

    check("W10 the checkout is deep, so the attribution has a history to read",
          any((s.get("with") or {}).get("fetch-depth") == 0 for s in steps), "")

    scripts_triggers = scripts.get("on", scripts.get(True)) or {}
    guarded = {
        ".github/scripts/**",
        ".github/workflows/scripts.yml",
        ".github/hardware-only-tests.txt",
        ".github/workflows/source-branch.yml",
        ".github/workflows/public-interface.yml",
        ".github/workflows/pr-reports.yml",
        ".github/dependabot.yml",
        VERSION_SOURCE,
        *(f".github/workflows/{name}" for name, _ in tiers),
        *(f".github/workflows/{name}" for name in token_holders),
    }
    # Per event, not across both. A file listed only under `push` leaves the guard not running on the
    # pull request that changes it, which is the whole case it exists for, and a union would call that
    # covered.
    for event in ("pull_request", "push"):
        watched = set((scripts_triggers.get(event) or {}).get("paths") or [])
        check(f"W11 the harness runs on {event} for every file it makes claims about",
              guarded <= watched, sorted(watched))

    # Every automated tier that runs the package scheme applies the same exclusions, from one file. A tier
    # that does not is where a hardware-only test stops being excluded and starts being a standing skip,
    # and it is silent: the tier stays green and reports a skip nobody reads.
    ci_text = CI_WORKFLOW.read_text()
    helper = "hardware-only-skips.sh"
    # Both halves, because reading the list and passing it to xcodebuild are separate acts and only the
    # second one excludes anything. Asserting the first alone stayed green with the expansion deleted.
    expansion = '${skips[@]+"${skips[@]}"}'
    for name, text in tiers:
        # Per step, not per file. A workflow's steps are separate commands, so asserting on the file as
        # one string lets a single guarded step vouch for every other package-test invocation beside it.
        # Named apart from the nightly job's own `steps` below, which is a list of step dicts. Reusing
        # that name here rebound it to a list of tuples and the later checks read the wrong thing.
        test_steps = package_test_steps(yaml.safe_load(text))
        check(f"W12 {name} has a package-test step the checks can read",
              bool(test_steps), "the scheme is named in the file but no run step was parsed")
        for job_name, script in test_steps:
            where = f"{name} ({job_name})"
            check(f"W12 {where} applies the shared hardware-only list in the step that tests",
                  helper in script and expansion in script,
                  (helper in script, expansion in script))
            # And fails closed when the list cannot be read. `read` succeeds on a here-string whatever
            # the command substitution inside it returned, so `read -r -a skips <<< "$(helper)"` drops
            # the failure and leaves the array empty: the step then runs the hardware-only tests with no
            # exclusions and passes, which is the silent skip the list exists to prevent.
            #
            # The guard has to leave, not merely exist. Asserting the `if !` line alone stayed green with
            # the `exit` deleted, and the step carried on with an empty array.
            guard = re.search(r"if ! exclusions=.*?\n(.*?)\n\s*fi\n", script, re.S)
            exits = bool(guard) and re.search(r"\bexit [1-9]", guard.group(1)) is not None
            substituted_into_read = 'read -r -a skips <<< "$(' in script
            check(f"W12f {where} refuses to run when the exclusion list cannot be read",
                  exits and not substituted_into_read, (bool(guard), exits, substituted_into_read))

    check("W12c the list is one file, not a copy in a workflow",
          not any("SecureStorageTests" in text for _, text in tiers),
          "an identifier is written into a workflow rather than the shared list")

    listed = [
        line.split("#", 1)[0].strip()
        for line in HARDWARE_LIST.read_text().splitlines()
        if line.split("#", 1)[0].strip()
    ]
    check("W12d the shared list is not empty, and every entry is a test identifier",
          listed and all("/" in entry and " " not in entry for entry in listed), listed)
    bundles = next((s for s in steps if s.get("id") == "bundles"), None)
    bundles_run = (bundles or {}).get("run", "")
    # `set -e` in a loop over two builds abandons the second the moment the first fails, which hides
    # whatever it was going to say. Every other step here continues on error for the same reason.
    check("W12e both live bundles are attempted whichever of them fails",
          "set -euo pipefail" not in bundles_run and "if ! xcodebuild" in bundles_run,
          bundles_run[:200])

    check("W13 the platform is named at workflow level, where the no-report path can read it",
          (nightly.get("env") or {}).get("PLATFORM") == "iOS", nightly.get("env"))

    # The liveness window and the job's own ceiling are one decision in two files. The alarm is armed when
    # a run reports and cancelled when the next one does, so a run that takes hours longer than the one
    # before it widens that gap; sized only from the 24-hour cadence, a slow-but-healthy night fires the
    # previous alarm. Tied here so raising the job bound without re-sizing the window fails rather than
    # producing a false alarm months later.
    sys.path.insert(0, str(SCRIPTS))
    import nightly_slack as poster_module  # noqa: PLC0415 - needs the path set above

    cadence_hours = 24
    delay_margin_hours = 1
    needed = cadence_hours + (job_bound or 0) / 60 + delay_margin_hours
    check("W14 the liveness window covers the cadence plus the longest healthy run",
          poster_module.SWITCH_HOURS >= needed,
          f"SWITCH_HOURS={poster_module.SWITCH_HOURS} needs >= {needed:.1f} "
          f"(24h cadence + {job_bound}min job bound + {delay_margin_hours}h delay)")

    # The release pushes the tag a consumer resolves by, so the order of its steps is the guarantee:
    # nothing starts before CI on the commit has passed, nothing is tagged that the gate refused or the suite
    # failed, and what is tagged is what was tested.
    release = yaml.safe_load(RELEASE_WORKFLOW.read_text())
    release_steps = [step for job in (release.get("jobs") or {}).values() for step in job.get("steps") or []]
    runs = [str(step.get("run", "")) for step in release_steps]

    def first(needle: str) -> int:
        return next((index for index, run in enumerate(runs) if needle in run), -1)

    release_jobs = release.get("jobs") or {}
    check_job, test_job = release_jobs.get("check") or {}, release_jobs.get("test") or {}
    build_job, publish_job = release_jobs.get("build") or {}, release_jobs.get("publish") or {}
    check_runs = [str(step.get("run", "")) for step in check_job.get("steps") or []]
    test_runs = [str(step.get("run", "")) for step in test_job.get("steps") or []]
    build_runs = [str(step.get("run", "")) for step in build_job.get("steps") or []]
    publish_runs = [str(step.get("run", "")) for step in publish_job.get("steps") or []]
    ci_run = next((run for run in check_runs if "actions/workflows/ci.yml/runs" in run), "")
    check("W15h the release starts only once CI on the commit's branch has completed with success",
          "actions/workflows/ci.yml/runs?head_sha=$COMMIT&branch=$BRANCH&event=push" in ci_run
          and (next((step.get("env") or {} for step in check_job.get("steps") or []
                     if "actions/workflows/ci.yml/runs" in str(step.get("run", ""))), {})
               .get("BRANCH") == "${{ steps.branch.outputs.branch }}")
          and '!= "completed success"' in ci_run
          and re.search(r"\bexit [1-9]", ci_run) is not None
          and (check_job.get("permissions") or {}).get("actions") == "read", ci_run[:160])

    gate_at = first("release-version.sh ")
    test_at, tag_at = first("xcodebuild test"), first("gh release create")
    check("W15 the release asks the gate for its version and tests before it tags",
          -1 not in (gate_at, test_at, tag_at) and gate_at < tag_at and test_at < tag_at, (gate_at, test_at, tag_at))
    # The commit checked out may predate release-newer.sh, so the workflow carries its lines rather than
    # running it, and the check job's step is exactly those lines and the refusal.
    newer_script = (REPO_ROOT / ".github" / "scripts" / "release-newer.sh").read_text().splitlines()
    ordering = [line.strip() for line in newer_script
                if line.strip().startswith(("release=", "tags=", "newest=", 'if [ -n "$newest" ]'))]
    refusal = [*ordering, 'echo "::error::the newest release is $newest, and $VERSION is lower"', "exit 1", "fi"]
    newer_at = next((index for index, run in enumerate(runs)
                     if [line.strip() for line in run.splitlines() if line.strip()] == refusal), -1)
    check("W15t a version below the newest release is refused in the check job with the script's lines, after "
          "the version is read",
          len(ordering) == 4 and newer_at != -1 and runs[newer_at] in check_runs and gate_at < newer_at < test_at
          and not any(".github/scripts/release-newer.sh" in run for run in runs), (gate_at, newer_at, test_at))

    # The release ships the commit its dispatch names, so a merge landing between the decision and the click
    # is not released. Both jobs check the name with one pattern, the publish job as data.
    triggers = release.get("on", release.get(True)) or {}
    commit_input = ((triggers.get("workflow_dispatch") or {}).get("inputs") or {}).get("commit") or {}
    sha_check = r'\[\[ ! "\$COMMIT" =~ (\S+) \]\]'
    # Second, after the main-dispatch refusal, and before anything is read.
    build_sha = re.search(sha_check, check_runs[1]) if len(check_runs) > 1 else None
    publish_sha = next((m for run in publish_runs for m in [re.search(sha_check, run)] if m), None)
    check("W15o the dispatch names the commit in full, checked first and checked again where the key is",
          commit_input.get("required") is True
          and build_sha is not None and build_sha.group(1) == "^[0-9a-f]{40}$"
          and re.search(r"\bexit [1-9]", check_runs[1]) is not None
          and publish_sha is not None and publish_sha.group(1) == build_sha.group(1),
          (commit_input, build_sha and build_sha.group(1), publish_sha and publish_sha.group(1)))
    on_branch_at = next((index for index, run in enumerate(runs)
                         if 'git merge-base --is-ancestor "$COMMIT" "refs/remotes/origin/$candidate"' in run
                         and re.search(r"\bexit [1-9]", run)), -1)
    ci_at, merged_at = first("actions/workflows/ci.yml/runs"), first("git merge-base --is-ancestor \"refs/tags/")
    # A job or step that continues past a failure, or runs on a condition, can carry a release past a refusal.
    continuing = [str(item.get("name")) for item in [*release_steps, *(release.get("jobs") or {}).values()]
                  if "continue-on-error" in item or "if" in item]
    check("W15p a commit not on its version's branch, or not passed by CI there, or cut before an earlier release "
          "is in main, is refused after the version is read and before the suite, and nothing runs past a "
          "failure or on a condition",
          -1 not in (on_branch_at, ci_at, merged_at) and gate_at < on_branch_at < ci_at < test_at
          and merged_at < test_at and all(runs[i] in check_runs for i in (on_branch_at, ci_at, merged_at))
          and not continuing, (gate_at, on_branch_at, ci_at, merged_at, test_at, continuing))
    # Each job checks out once: the check job the input, every later job the commit the check job passed on.
    checkouts_by_job = {name: [step for step in (job.get("steps") or [])
                               if str(step.get("uses", "")).startswith("actions/checkout")]
                        for name, job in release_jobs.items()}
    checkout_refs = {name: [(step.get("with") or {}).get("ref") for step in steps]
                     for name, steps in checkouts_by_job.items()}
    expected_refs = {"check": ["${{ inputs.commit }}"], "test": ["${{ needs.check.outputs.commit }}"],
                     "build": ["${{ needs.check.outputs.commit }}"], "publish": ["${{ needs.check.outputs.commit }}"]}
    # Set once per job, and the tree is never moved off it afterwards.
    step_commits = [step.get("name") for step in release_steps if "COMMIT" in (step.get("env") or {})]
    moves = [line.strip() for run in runs for line in run.splitlines()
             if re.search(r"\bgit (checkout|switch|reset)\b", line)]
    # All of history: the branch check reads the remote branches, and the tag checks read the tags.
    depths = [((checkouts_by_job.get(name) or [{}])[0].get("with") or {}).get("fetch-depth")
              for name in ("check", "publish")]
    check("W15q every job checks out and acts on the named commit",
          checkout_refs == expected_refs and depths == [0, 0]
          and (check_job.get("outputs") or {}).get("commit") == "${{ inputs.commit }}"
          and (check_job.get("env") or {}).get("COMMIT") == "${{ inputs.commit }}"
          and (publish_job.get("env") or {}).get("COMMIT") == "${{ needs.check.outputs.commit }}"
          and not step_commits and not moves,
          (checkout_refs, depths, check_job.get("env"), publish_job.get("env"), step_commits, moves))
    # The approval page shows the run, not the commit, so the run's summary is where the approver reads it.
    summary_run = next((run for run in check_runs if "$GITHUB_STEP_SUMMARY" in run), "")
    check("W15r the run summary names the commit and its subject line for the approver",
          'echo "Releasing \\`$VERSION\\` from \\`$COMMIT\\`:"' in summary_run
          and 'git log -1 --format=%s "$COMMIT"' in summary_run, summary_run[:160])
    # The run's own commit is main's head at the click. The summary shows it and the version is read by its
    # script, and nothing else names it.
    own = [line.strip() for line in RELEASE_WORKFLOW.read_text().splitlines()
           if re.search(r"GITHUB_SHA|github\.sha", line)]
    check("W15s only the run summary and the version's script name the run's own commit",
          own == ['git show "$GITHUB_SHA:.github/scripts/release-version.sh" > .github/scripts/release-version.sh',
                  'echo "The workflow runs from \\`$GITHUB_SHA\\` on main."'], own)
    check("W15b no input is interpolated into a script body",
          not any("inputs." in run for run in runs), [run[:80] for run in runs if "inputs." in run])
    tag_run = runs[tag_at] if tag_at != -1 else ""
    # The release page is public, so its body is the dispatch input and nothing else: no commit
    # subject reaches it, and an input that is empty or only whitespace refuses the run in the check job,
    # before the approval is asked for.
    notes_refusal = [
        'if [ -z "${RELEASE_NOTES//[[:space:]]/}" ]; then',
        'echo "::error::release_notes is blank, and a release is published with notes written for it"',
        'exit 1',
        'fi',
    ]
    notes_step = next((step for step in check_job.get("steps") or []
                       if step.get("name") == "Check the release notes are written"), {})
    notes_lines = [line.strip() for line in str(notes_step.get("run", "")).splitlines() if line.strip()]
    notes_input = ((triggers.get("workflow_dispatch") or {}).get("inputs") or {}).get("release_notes") or {}
    check("W15w the release notes are the dispatch input, and a blank one is refused before the approval",
          notes_lines == notes_refusal
          and (notes_step.get("env") or {}).get("RELEASE_NOTES") == "${{ inputs.release_notes }}"
          and "printf '%s\\n' \"$RELEASE_NOTES\" > release-notes.md" in tag_run
          and '--notes-file release-notes.md' in tag_run
          and 'gh release edit "$VERSION" --notes-file release-notes.md' in tag_run
          and (publish_job.get("env") or {}).get("RELEASE_NOTES") == "${{ inputs.release_notes }}"
          and notes_input.get("required") is True
          and not any('git log' in run for run in publish_runs),
          tag_run[:200])
    # On the command that creates the tag, not anywhere in the step: the release targets the commit
    # the suite tested.
    check("W15c the release tags the commit that was tested",
          re.search(r'gh release create "\$VERSION" --draft --target "\$COMMIT"', tag_run) is not None
          and re.search(r'git tag -a "\$VERSION" -m "[^"]*" -m "[^"]*" "\$COMMIT"', tag_run) is not None, tag_run[:200])
    # The tag is permanent and public, so it names the run, which carries who dispatched and who approved.
    check("W15x the tag names the SDK, the version and the run that made it, and no person",
          'git tag -a "$VERSION" -m "Payabli iOS SDK $VERSION" '
          '-m "Released by $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" "$COMMIT"' in tag_run
          and "GITHUB_ACTOR" not in tag_run and "github.actor" not in tag_run, tag_run[:200])
    # The release re-runs what CI runs without a device: the package suite and the sample app's step sequences,
    # on the image it builds with.
    ci_demo = next((step.get("run", "") for step in (yaml.safe_load(CI_WORKFLOW.read_text())["jobs"]
                                                      .get("test-demo") or {}).get("steps") or []
                    if "-scheme PayabliDemoFlowTests" in step.get("run", "")), "")
    release_demo = next((run for run in (step.get("run", "") for step in test_job.get("steps") or [])
                         if "-scheme PayabliDemoFlowTests" in run), "")
    demo_flags = ("xcodebuild test", "-project Example/PayabliDemo/PayabliDemo.xcodeproj",
                  '-destination "platform=iOS Simulator,id=$SIMULATOR_ID"', "-clonedSourcePackagesDirPath .build/checkouts")
    check("W15y the release tests the sample app's step sequences as CI does",
          bool(ci_demo) and all(flag in ci_demo and flag in release_demo for flag in demo_flags),
          release_demo[:300])
    before_publish = {"check": check_job, "test": test_job, "build": build_job}
    check("W15i only the publish job runs in the release environment, and no job before it can write",
          publish_job.get("environment") == "release"
          and all(job and "environment" not in job and (job.get("permissions") or {}).get("contents") == "read"
                  for job in before_publish.values()),
          {name: (job.get("environment"), job.get("permissions")) for name, job in before_publish.items()})
    # The deploy key is readable only by a job that runs none of the repository's build: code the tests or
    # the build ran could otherwise put its own git, gh or ssh ahead on PATH and be handed the key.
    publish_text = yaml.safe_dump(publish_job)
    before_text = yaml.safe_dump(before_publish)
    runs_build = [needle for needle in ("xcodebuild", "build_release_frameworks.sh", "ios-toolchain",
                                        "hardware-only-skips.sh", "Scripts/", ".github/scripts/", "./")
                  if needle in publish_text]
    check("W15l the job holding the deploy key needs every other job and runs none of their work",
          publish_job.get("needs") == ["check", "test", "build"] and not runs_build
          and "secrets." not in before_text, (publish_job.get("needs"), runs_build))
    # A job's size is its retry size: "Re-run failed jobs" repeats only the failed job and what needs it, so a
    # failed test is re-run without rebuilding the XCFrameworks, and publish uploads the ones already built.
    uploads = [step for step in build_job.get("steps") or []
               if str(step.get("uses", "")).startswith("actions/upload-artifact")]
    retention = int(((uploads or [{}])[0].get("with") or {}).get("retention-days") or 0)
    check("W15u the suite and the XCFrameworks are separate jobs that each need only the check, and the built "
          "files outlast a later re-run of the suite",
          test_job.get("needs") == "check" and build_job.get("needs") == "check"
          and any("xcodebuild test" in run for run in test_runs)
          and not any("build_release_frameworks.sh" in run for run in test_runs)
          and any("build_release_frameworks.sh" in run for run in build_runs)
          and not any("xcodebuild test" in run for run in build_runs)
          and retention >= 30 and ((uploads or [{}])[0].get("with") or {}).get("overwrite") is True,
          (test_job.get("needs"), build_job.get("needs"), retention))
    # "Re-run failed jobs" does not re-run the check job, so the job that tags reads the tags again: a release
    # cut since the check would otherwise be overtaken by this one. The same lines as the script, as data.
    def holds_refusal(run: str) -> bool:
        lines = [line.strip() for line in run.splitlines() if line.strip()]
        return any(lines[at:at + len(refusal)] == refusal for at in range(len(lines)))

    # The whole refusal, unbroken, so the re-check still stops a release rather than only computing.
    recheck_at = next((index for index, run in enumerate(publish_runs) if holds_refusal(run)), -1)
    publish_tag_at = next((index for index, run in enumerate(publish_runs) if "gh release create" in run), -1)
    check("W15v the job that tags checks the version against the newest release again, with the script's lines",
          len(ordering) == 4 and recheck_at != -1 and recheck_at < publish_tag_at, (ordering, recheck_at, publish_tag_at))
    # An earlier release cut while this one waited for approval is looked for again where the tag is created,
    # with the check job's own lines, so the two copies cannot come to decide differently.
    merged_check = workflow_step(RELEASE_WORKFLOW, "check", "Check every earlier release is in main and in the commit")
    merged_again = workflow_step(RELEASE_WORKFLOW, "publish",
                                 "Check again that every earlier release is in main and in the commit")
    again_at = next((index for index, run in enumerate(publish_runs) if run == merged_again), -1)
    check("W15x the job that tags checks every earlier release again, with the check job's lines, before tagging",
          merged_check is not None and merged_again == merged_check and -1 < again_at < publish_tag_at,
          (again_at, publish_tag_at))
    # The publish job checks the reported version as data with the gate's own pattern, so the two cannot
    # accept different versions without this failing.
    gate_pattern = re.search(r'\[\[ "\$declared" =~ (\S+) \]\]', GATE_SCRIPT.read_text())
    publish_pattern = next((m for run in publish_runs
                            for m in [re.search(r'\[\[ "\$BUILT_VERSION" =~ (\S+) \]\]', run)] if m), None)
    check("W15m the publish job checks the reported version with the gate's pattern, on main only",
          gate_pattern is not None and publish_pattern is not None
          and gate_pattern.group(1) == publish_pattern.group(1)
          and any('[ "$GITHUB_REF" != "refs/heads/main" ]' in run for run in publish_runs),
          (gate_pattern and gate_pattern.group(1), publish_pattern and publish_pattern.group(1)))
    # The tag ruleset lets only the deploy key create a tag, so the push goes through it, to a host whose
    # key came from GitHub's API rather than from the first connection.
    text = RELEASE_WORKFLOW.read_text()
    check("W15j the tag is pushed with the deploy key to a verified host, and that key is the only secret",
          "ssh -i $key" in tag_run and "StrictHostKeyChecking=yes" in tag_run
          and "gh api meta --jq '.ssh_keys[]" in tag_run
          and set(re.findall(r"secrets\.(\w+)", text)) == {"RELEASE_DEPLOY_KEY"},
          sorted(set(re.findall(r"secrets\.(\w+)", text))))
    order = [tag_run.find(needle) for needle in ("--draft --target", "git push", "--draft=false")]
    check("W15k the draft is published only after its tag is pushed",
          -1 not in order and order == sorted(order), order)
    build_at = first("build_release_frameworks.sh")
    check("W15g the release builds the XCFrameworks before publishing and attaches the one bundle",
          build_at != -1 and build_at < tag_at and 'bundle="build/release/payabli-ios-sdk-$VERSION.zip"' in tag_run
          and '"$bundle" build/release/checksums.txt' in tag_run and '[ ! -f "$bundle" ]' in tag_run,
          (build_at, tag_at))
    checkouts = [step for step in release_steps if str(step.get("uses", "")).startswith("actions/checkout")]
    check("W15f the release leaves no credential in .git/config for the code under test",
          bool(checkouts) and all((step.get("with") or {}).get("persist-credentials") is False for step in checkouts),
          [(step.get("with") or {}).get("persist-credentials") for step in checkouts])
    # A run that failed part way is resumed rather than blocked by what it left: a draft on this commit is
    # reused, a tag on this commit is not pushed twice, and a published release or a tag elsewhere is refused.
    check("W15n a failed release resumes, and refuses what it cannot resume",
          'gh release upload "$VERSION" --clobber' in tag_run and '"true $COMMIT")' in tag_run
          and re.search(r'"false "\*\)\s*\n\s*echo "::error::release \$VERSION is already published"\s*\n\s*exit 1',
                        tag_run) is not None
          and 'if [ -z "$TAGGED" ]; then' in tag_run
          and any('[ "$tagged" != "$COMMIT" ]' in run and "exit 1" in run for run in check_runs)
          and any('[ "$tagged" != "$COMMIT" ]' in run and "exit 1" in run for run in publish_runs),
          tag_run[:120])
    check("W15e the release runs only when dispatched", set(triggers) == {"workflow_dispatch"}, sorted(triggers))

    # Only a release is ever tagged: a public tag reaches every clone and every range resolution.
    tagging = []
    for path in sorted(p for p in RELEASE_WORKFLOW.parent.iterdir() if p.suffix in WORKFLOW_SUFFIXES):
        text = path.read_text()
        if path != RELEASE_WORKFLOW and re.search(r"git (tag|push)\b|gh release create", text):
            tagging.append(path.name)
    check("W15d no workflow but the release creates a tag", not tagging, tagging)

    # The interface is checked twice: on the pull request, in a workflow of its own, and by the release, against
    # the build it is about to publish. Never in ci.yml, whose result on main the release reads, so a CI build
    # is never what decides a release.
    interface = yaml.safe_load(INTERFACE_WORKFLOW.read_text())
    interface_triggers = interface.get("on", interface.get(True)) or {}
    check("W16 the interface check runs on pull requests only",
          set(interface_triggers) == {"pull_request"}, sorted(interface_triggers))
    running = sorted(path.name for path in RELEASE_WORKFLOW.parent.iterdir()
                     if path.suffix in WORKFLOW_SUFFIXES and path not in (INTERFACE_WORKFLOW, RELEASE_WORKFLOW)
                     and "dump-public-interface" in path.read_text())
    check("W16a no workflow but its own and the release runs the interface check", not running, running)
    build_steps = build_job.get("steps") or []
    build_step_runs = [str(step.get("run", "")) for step in build_steps]
    built_at = next((index for index, run in enumerate(build_step_runs) if "build_release_frameworks.sh" in run), -1)
    compared_at = next((index for index, run in enumerate(build_step_runs)
                        if "dump-public-interface.sh" in run and "--products build/release/" in run
                        and re.search(r'if \[ "\$shipped" != "\$recorded" \]; then\n\s*echo [^\n]*\n\s*exit [1-9]', run)
                        and re.search(r'--triple "\$triple"[\s\S]*slice\'s interface differs[^\n]*\n\s*exit [1-9]', run)
                        and re.search(r'if ! diff -ru API [^\n]*; then\n\s*echo [^\n]*\n\s*exit [1-9]', run)), -1)
    uploaded_at = next((index for index, step in enumerate(build_steps)
                        if "upload-artifact" in str(step.get("uses", ""))), -1)
    publish_needs = publish_job.get("needs") or []
    check("W16c the release compares the interface of its own build with API/ before handing it to publish",
          -1 < built_at < compared_at < uploaded_at
          and not build_steps[compared_at].get("continue-on-error")
          and not build_job.get("continue-on-error")
          and "build" in ([publish_needs] if isinstance(publish_needs, str) else publish_needs),
          (built_at, compared_at, uploaded_at, publish_needs))
    # The step's own normalization, run over a device flag line and simulator ones: only the target's architecture
    # and simulator suffix may be ignored.
    compare_run = build_step_runs[compared_at] if compared_at > -1 else ""
    untargeted = re.search(r"^\s*(untargeted\(\) \{.*\})$", compare_run, re.M)
    flags = "// swift-module-flags: -target {} -enable-library-evolution -language-mode 5 -O -module-name M\n"
    device = flags.format("arm64-apple-ios16.7")
    def same_as_device(line: str) -> bool | None:
        if untargeted is None or 'diff -u <(untargeted "$record")' not in compare_run:
            return None
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "a").write_text(device + "public struct S {}\n")
            (Path(tmp) / "b").write_text(line + "public struct S {}\n")
            script = untargeted.group(1) + '\ndiff <(untargeted "$1") <(untargeted "$2") > /dev/null'
            return subprocess.run(["bash", "-c", script, "_", f"{tmp}/a", f"{tmp}/b"],
                                  timeout=30, check=False).returncode == 0
    cases = {
        flags.format("arm64-apple-ios16.7-simulator"): True,
        flags.format("x86_64-apple-ios16.7-simulator"): True,
        flags.format("arm64-apple-ios17.0-simulator"): False,
        flags.format("arm64-apple-ios16.7-simulator").replace("-language-mode 5", "-language-mode 6"): False,
        flags.format("arm64-apple-ios16.7-simulator").replace(" -enable-library-evolution", ""): False,
    }
    outcomes = {line.split(": ", 1)[1].strip(): same_as_device(line) for line in cases}
    check("W16d a simulator slice is compared on every module flag but its target's architecture and suffix",
          list(outcomes.values()) == list(cases.values()), outcomes)
    interface_steps =[step for job in (interface.get("jobs") or {}).values() for step in job.get("steps") or []]
    compare = next((str(step.get("run", "")) for step in interface_steps
                    if "dump-public-interface.sh API" in str(step.get("run", ""))), "")
    removed_at, dumped_at = compare.find("rm API/*.swiftinterface"), compare.find("dump-public-interface.sh API")
    check("W16b the records are deleted before the dump, must be tracked, and must match exactly",
          -1 < removed_at < dumped_at
          and "git ls-files --error-unmatch" in compare
          and "git diff --exit-code -- API/" in compare
          and not any(step.get("continue-on-error") for step in interface_steps)
          and not any(job.get("continue-on-error") for job in (interface.get("jobs") or {}).values()),
          compare[:160])


# --------------------------------------------------------------------------------------------------
# The Release seam check.
#
# CI only ever hands it a clean object, so a pattern that stopped matching a seam, or a failure read as clean,
# would pass every run. It runs here against symbol lists the way `swift-demangle` prints them: `nm` is a stub
# that prints the object's text and `xcrun swift-demangle` passes it through.
# --------------------------------------------------------------------------------------------------

SEAM_CHECK = REPO_ROOT / ".github" / "scripts" / "release-test-seams.sh"

# Lines from the branch's own Release object. The `deviceIdentity` field is not a seam and must not match.
RELEASE_SESSION_SYMBOLS = [
    "D metaclass for PayabliSDKCore.PayabliSession",
    "D type metadata for PayabliSDKCore.PayabliSession",
    "full type metadata for PayabliSDKCore.PayabliSession",
    "s __DATA_PayabliSDKCore.PayabliSession",
    "s __IVARS_PayabliSDKCore.PayabliSession",
    "s __METACLASS_DATA_PayabliSDKCore.PayabliSession",
    "S async function pointer to PayabliSDKCore.PayabliSession.renewRefusedToken() async throws -> Swift.Bool",
    "s direct field offset for PayabliSDKCore.PayabliSession.auth : PayabliSDKCore.PayabliAuth",
    "S direct field offset for PayabliSDKCore.PayabliSession.config : PayabliSDKCore.PayabliConfig",
    "S direct field offset for PayabliSDKCore.PayabliSession.deviceIdentity : PayabliSDKCore.DeviceIdentity",
    "s direct field offset for PayabliSDKCore.PayabliSession.machine : PayabliSDKCore.SessionStateMachine",
    "outlined variable #0 of PayabliSDKCore.PayabliSession.init(config: PayabliSDKCore.PayabliConfig, wiring: "
    "PayabliSDKCore.SessionWiring, sink: PayabliSDKCore.SdkStateSink, predecessor: PayabliSDKCore.TelemetryClient?) "
    "-> PayabliSDKCore.PayabliSession",
]

# One line per seam, in the demangled form, and the name the check must report for it.
# Field names as the branch's Release object stores them: the session's device identity, and nothing of the wiring.
RELEASE_FIELD_RECORDS = ["deviceIdentity", "deviceIdentity"]

# The wiring's members, as a Release object whose wiring stores them names them (measured on a Release build of
# the Debug wiring).
STORED_WIRING_FIELDS = ["urlSession", "telemetryTransport", "makeSession"]

RELEASE_SEAMS = {
    "urlSession": "T PayabliSDKCore.PayabliSession.init(config: PayabliSDKCore.PayabliConfig, urlSession: "
                  "__C.NSURLSession) -> PayabliSDKCore.PayabliSession",
    "deviceIdentity": "T PayabliSDKCore.PayabliSession.init(config: PayabliSDKCore.PayabliConfig, deviceIdentity: "
                      "PayabliSDKCore.DeviceIdentity?) -> PayabliSDKCore.PayabliSession",
    "telemetryTransport": "T static PayabliSDKCore.PayabliSession.install(config: PayabliSDKCore.PayabliConfig, "
                          "telemetryTransport: PayabliSDKCore.TelemetryTransport?) throws -> "
                          "PayabliSDKCore.PayabliSession",
    "makeSession": "T static PayabliSDKCore.PayabliSession.initialize(config: PayabliSDKCore.PayabliConfig, "
                   "makeSession: (PayabliSDKCore.PayabliConfig) throws -> PayabliSDKCore.PayabliSession) async "
                   "throws -> PayabliSDKCore.PayabliSession",
    "resetForTesting": "T static PayabliSDKCore.PayabliSession.resetForTesting() -> ()",
    "testTelemetryTransport": "S static PayabliSDKCore.PayabliSession.testTelemetryTransport : "
                              "PayabliSDKCore.TelemetryTransport?",
}


def run_seam_check(tmp: Path, symbols: list[str] | None, *, failing: str = "",
                   args: list[str] | None = None) -> tuple[int, str, str]:
    """Run the real seam check against a products directory whose core object holds `symbols`.

    - Parameter tmp: an empty directory the run may write into.
    - Parameter symbols: the object's symbol lines, or `None` for no object at all.
    - Parameter failing: a tool (`nm`, `strings` or `grep`) that exits with an error instead of running.
    - Parameter args: the arguments to pass, the products directory when not given.
    - Returns: the exit status, standard output and standard error.
    """
    products, bin_dir = tmp / "products", tmp / "bin"
    for directory in (products, bin_dir):
        shutil.rmtree(directory, ignore_errors=True)
        directory.mkdir(parents=True)
    if symbols is not None:
        (products / "PayabliSDKCore.o").write_text("\n".join(symbols) + "\n", encoding="utf-8")
    stubs = {"nm": 'cat "$1"\n', "xcrun": '[ "$1" = swift-demangle ] && cat\n', "strings": 'cat "$2"\n'}
    if failing:
        stubs[failing] = "exit 2\n"
    for name, body in stubs.items():
        (bin_dir / name).write_text("#!/usr/bin/env bash\n" + body)
        (bin_dir / name).chmod(0o755)
    env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}"}
    result = subprocess.run(["bash", str(SEAM_CHECK), *(args if args is not None else [str(products)])],
                            capture_output=True, text=True, timeout=60, check=False, env=env)
    return result.returncode, result.stdout, result.stderr


def test_seam_check() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        code, out, err = run_seam_check(root, [*RELEASE_SESSION_SYMBOLS, *RELEASE_FIELD_RECORDS])
        check("W28 the seam check passes the branch's Release session symbols and field records",
              code == 0 and "no test seam" in out, (code, out, err))

        missed = {}
        for name, line in RELEASE_SEAMS.items():
            code, out, err = run_seam_check(root, [*RELEASE_SESSION_SYMBOLS, line])
            if code != 1 or name not in err or "no test seam" in out:
                missed[name] = (code, err[-200:])
        check("W28b the seam check fails on each seam and names it", not missed, missed)

        code, out, err = run_seam_check(root, RELEASE_SESSION_SYMBOLS[:9])
        check("W28c the seam check fails on an object naming fewer than ten session symbols",
              code == 1 and "almost no session symbols" in err, (code, out, err))

        code, out, err = run_seam_check(root, RELEASE_SESSION_SYMBOLS, failing="nm")
        check("W28d the seam check fails when the object cannot be read",
              code != 0 and "no test seam" not in out, (code, out, err))

        code, out, err = run_seam_check(root, [*RELEASE_SESSION_SYMBOLS, RELEASE_SEAMS["urlSession"]], failing="grep")
        check("W28e the seam check fails when the seam search errors",
              code == 1 and "seam search failed" in err and "no test seam" not in out, (code, out, err))

        no_object = run_seam_check(root, None)
        no_argument = run_seam_check(root, None, args=[])
        check("W28f the seam check fails with no object, and with no argument as a usage error",
              no_object[0] == 1 and "no Release core object" in no_object[2]
              and no_argument[0] == 2 and "usage" in no_argument[2], (no_object, no_argument))

        missed = {}
        for name in STORED_WIRING_FIELDS:
            code, out, err = run_seam_check(root, [*RELEASE_SESSION_SYMBOLS, *RELEASE_FIELD_RECORDS, name])
            if code != 1 or "stores test replacements" not in err or name not in err or "no test seam" in out:
                missed[name] = (code, err[-200:])
        check("W28g the seam check fails on each stored wiring member and names it", not missed, missed)

        code, out, err = run_seam_check(root, RELEASE_SESSION_SYMBOLS)
        check("W28h the seam check fails on an object with no field records",
              code == 1 and "no field records" in err, (code, out, err))

        code, out, err = run_seam_check(root, [*RELEASE_SESSION_SYMBOLS, *RELEASE_FIELD_RECORDS], failing="strings")
        check("W28i the seam check fails when the field records cannot be read",
              code != 0 and "no test seam" not in out, (code, out, err))


# --------------------------------------------------------------------------------------------------
# The exclusion helper.
#
# Two workflows pass its output straight to xcodebuild, so a wrong answer here excludes the wrong tests or
# none at all, and nothing downstream notices: the suite still passes, and a test that should have been
# excluded reports a standing skip instead. It had no checks at all until an entry with an embedded tab was
# found being joined into a name that matches no test, with the helper exiting 0.
# --------------------------------------------------------------------------------------------------

def run_helper(entries: str, tmp: Path, *, write_list: bool = True) -> tuple[int, str, str]:
    """Run the real helper against a synthetic list, in a tree shaped the way it resolves paths."""
    root = tmp / "helper"
    if root.exists():
        shutil.rmtree(root)
    (root / "scripts").mkdir(parents=True)
    shutil.copy(REPO_ROOT / ".github/scripts/hardware-only-skips.sh", root / "scripts")
    if write_list:
        (root / "hardware-only-tests.txt").write_text(entries, encoding="utf-8")
    result = subprocess.run(
        [str(root / "scripts" / "hardware-only-skips.sh")],
        capture_output=True, text=True, timeout=60, check=False,
    )
    return result.returncode, result.stdout, result.stderr


def test_helper() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)

        code, out, _ = run_helper("A/B/c\nD/E/f\n", root)
        check("H1 every entry becomes one exclusion argument",
              code == 0 and out.split() == ["-skip-testing:A/B/c", "-skip-testing:D/E/f"], (code, out))

        code, out, _ = run_helper(
            "# a comment\n\n   \nA/B/c   # trailing note\n   D/E/f\n", root
        )
        check("H2 comments, blank lines and surrounding space are ignored",
              code == 0 and out.split() == ["-skip-testing:A/B/c", "-skip-testing:D/E/f"], (code, out))

        # The one that shipped wrong. Deleting the tab produced `Target/Class/methodAmethodB`, which names
        # no test, so xcodebuild excluded nothing and the helper reported success.
        code, out, err = run_helper("Target/Class/methodA\tmethodB\n", root)
        check("H3 an identifier with whitespace inside it is refused rather than joined",
              code != 0 and not out.strip(), (code, out))
        check("H3b and the refusal says which entry it was",
              "whitespace" in err and "methodA" in err, err[:200])

        code, out, _ = run_helper("# nothing but a comment\n", root)
        check("H4 an empty list produces no arguments and still succeeds",
              code == 0 and out.strip() == "", (code, out))

        code, _, err = run_helper("", root, write_list=False)
        check("H5 a missing list fails rather than silently excluding nothing",
              code != 0 and "no hardware-only test list" in err, (code, err[:200]))

        code, out, _ = run_helper("A/B/c", root)
        check("H6 a final entry with no trailing newline is still read",
              code == 0 and out.split() == ["-skip-testing:A/B/c"], (code, out))


# --------------------------------------------------------------------------------------------------
# The release version gate.
#
# A tag is the publication: a consumer resolves the package by it, and a pushed tag cannot be taken back
# from anyone who already resolved it. So the gate is run against a synthetic tree, one refusal at a time,
# and once against the real tree to prove it reads the declaration the source actually carries.
# --------------------------------------------------------------------------------------------------

def version_source(declarations: list[str]) -> str:
    body = "\n".join(f'    public static var version: String {{\n        "{value}"\n    }}'
                     for value in declarations)
    return f"import Foundation\n\npublic enum PayabliCore {{\n{body}\n}}\n"


def run_gate(args: list[str], tmp: Path, *, declarations: list[str] | None = None,
             root: Path | None = None) -> tuple[int, str, str]:
    """Run the real gate, against a synthetic tree unless `root` names one."""
    if root is None:
        root = tmp / "gate"
        if root.exists():
            shutil.rmtree(root)
        (root / ".github" / "scripts").mkdir(parents=True)
        shutil.copy(REPO_ROOT / ".github/scripts/release-version.sh", root / ".github" / "scripts")
        if declarations is not None:
            source = root / "Sources" / "PayabliSDKCore" / "PayabliSDKCore.swift"
            source.parent.mkdir(parents=True)
            source.write_text(version_source(declarations), encoding="utf-8")
    result = subprocess.run(
        [str(root / ".github" / "scripts" / "release-version.sh"), *args],
        capture_output=True, text=True, timeout=60, check=False,
    )
    return result.returncode, result.stdout, result.stderr


def run_newer(args: list[str], tmp: Path, tags: list[str] | None,
              config: dict[str, str] | None = None) -> tuple[int, str, str]:
    """Run the real ordering check in a synthetic repository holding `tags`, or outside any repository."""
    root = tmp / "newer"
    if root.exists():
        shutil.rmtree(root)
    root.mkdir()
    if tags is not None:
        commands = [["init", "-q"], ["commit", "-q", "--allow-empty", "-m", "one"]]
        commands += [["tag", "-a", tag, "-m", tag] for tag in tags]
        for command in commands:
            subprocess.run(["git", *command], cwd=root, check=True, capture_output=True, timeout=60, env=GIT_ISOLATED)
    try:
        result = subprocess.run(
            [str(REPO_ROOT / ".github" / "scripts" / "release-newer.sh"), *args],
            cwd=root, capture_output=True, text=True, timeout=60, check=False,
            env={**GIT_ISOLATED, "GIT_CEILING_DIRECTORIES": str(tmp), "GIT_CONFIG_COUNT": str(len(config or {})),
                 **{f"GIT_CONFIG_{kind}_{index}": value
                    for index, (key, val) in enumerate((config or {}).items())
                    for kind, value in (("KEY", key), ("VALUE", val))}},
        )
    except OSError as error:
        # Reported as a result, so a missing or unrunnable script fails each check rather than ending the run.
        return 127, "", str(error)
    return result.returncode, result.stdout, result.stderr


def test_release() -> None:
    main_ref = "refs/heads/main"
    branch_ref = "refs/heads/feature/something"
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        declared = ["0.4.1"]
        source = root / "gate" / "Sources" / "PayabliSDKCore" / "PayabliSDKCore.swift"

        code, out, err = run_gate([main_ref], root, declarations=declared)
        check("R1 a release from main is the declared version",
              code == 0 and out == "0.4.1\n", (code, out, err[:200]))

        code, out, err = run_gate([branch_ref], root, declarations=declared)
        check("R2 a release from a branch is refused",
              code == 1 and not out and "refs/heads/main" in err, (code, out, err[:200]))

        for label, value in {
            "R3 a declared version that is not major.minor.patch is refused": "0.4",
            "R3b a declared version with a v prefix is refused": "v0.4.1",
            "R3c a declared version that is a pre-release is refused": "0.4.1-QA.20260923143000",
            "R3d a declared version with a leading zero is refused": "0.04.1",
        }.items():
            code, out, err = run_gate([main_ref], root, declarations=[value])
            check(label, code == 1 and not out and "not <major>.<minor>.<patch>" in err, (code, out, err[:200]))

        code, out, err = run_gate([main_ref], root, declarations=[])
        check("R4 a source with no declared version is refused",
              code == 1 and not out and "declares version 0 times" in err, (code, out, err[:200]))

        code, out, err = run_gate([main_ref], root, declarations=["0.4.1", "0.4.1"])
        check("R5 a source declaring the version twice is refused",
              code == 1 and not out and "declares version 2 times" in err, (code, out, err[:200]))

        # A dead declaration in the literal's shape beside a live one in another: a text read cannot tell
        # which the compiler sees, so neither is taken.
        run_gate([main_ref], root, declarations=declared)
        source.write_text("public enum PayabliCore {\n#if false\n    public static var version: String {\n"
                          "        \"9.9.9\"\n    }\n#endif\n    public static var version: String {\n"
                          "        return \"0.4.1\"\n    }\n}\n", encoding="utf-8")
        code, out, err = run_gate([main_ref], root, root=root / "gate")
        check("R5b a declaration hidden in dead code is not read as the version",
              code == 1 and "9.9.9" not in out, (code, out, err[:200]))

        source.write_text("public enum PayabliCore {\n    public static var version: String { \"0.4.1\" }\n}\n",
                          encoding="utf-8")
        code, out, err = run_gate([main_ref], root, root=root / "gate")
        check("R5c a declaration in any shape but the formatted one is refused",
              code == 1 and not out and "as a literal" in err, (code, out, err[:200]))

        code, out, err = run_gate([main_ref], root)
        check("R6 a tree with no version source is refused",
              code == 1 and not out and "no version source" in err, (code, out, err[:200]))

        code, out, _ = run_gate([], root, declarations=declared)
        check("R7 no argument exits 2", code == 2 and not out, (code, out))
        code, out, _ = run_gate([main_ref, "20260923143000"], root, declarations=declared)
        check("R7b an argument it does not take exits 2 rather than being ignored", code == 2 and not out,
              (code, out))

        # Against the real tree, asserting only the shape, so the check survives a version bump and proves
        # the gate reads the declaration as the source writes it.
        code, out, err = run_gate([main_ref], root, root=REPO_ROOT)
        check("R8 the gate reads the version the real source declares",
              code == 0 and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+\n", out) is not None, (code, out, err[:200]))

        # A version lower than the newest release would be published after it, so it is refused. Equal
        # passes, because the existing-tag check decides whether that tag is this release resumed.
        for label, tags, version, accepted in (
            ("R9 a first release is accepted", [], "0.1.0", True),
            ("R9b a version above the newest release is accepted", ["0.1.0", "0.2.0"], "0.2.1", True),
            ("R9c the newest release's own version is accepted", ["0.1.0", "0.2.0"], "0.2.0", True),
            ("R9d a version below the newest release is refused", ["1.1.0", "1.2.0"], "1.1.5", False),
            ("R9e components compare as numbers, not text", ["1.9.0"], "1.10.0", True),
            ("R9f a lower minor version is refused whatever its patch", ["1.10.0"], "1.9.9", False),
            ("R9g a lower patch version is refused", ["1.2.3"], "1.2.2", False),
            ("R9h a lower major version is refused whatever follows it", ["2.0.0"], "1.99.99", False),
            ("R9i a tag that is not a release is not compared", ["9.0.0-rc1", "v9.0.0", "nightly"], "1.0.0", True),
            ("R9m a tag with a leading zero is not a release", ["010.0.0"], "1.0.0", True),
            ("R9n the newest release is found whatever order the tags are listed in", ["1.9.0", "1.10.0"], "1.9.5",
             False),
            ("R9o a component too large for shell arithmetic still compares",
             ["1.2.0", "9223372036854775808.0.0"], "2.0.0", False),
            ("R9p a version too large for shell arithmetic is above every smaller release",
             ["1.2.0"], "9223372036854775808.0.0", True),
        ):
            code, out, err = run_newer([version], root, tags)
            if accepted:
                check(label, code == 0, (code, out, err[:200]))
            else:
                check(label, code == 1 and max(tags, key=lambda t: [int(p) for p in t.split(".")]) in err,
                      (code, out, err[:200]))

        # A developer's formatting and sorting settings change what `git tag` prints, never what is read.
        code, out, err = run_newer(["1.0.0"], root, ["1.2.0", "1.3.0", "1.4.0"],
                                   {"column.ui": "always", "tag.sort": "version:refname"})
        check("R9q no git setting hides a release", code == 1 and "1.4.0" in err, (code, out, err[:200]))

        code, out, err = run_newer(["0.1.0"], root, None)
        check("R9j outside a repository it refuses rather than finding no releases", code != 0, (code, out, err[:200]))
        code, out, err = run_newer(["1.2"], root, [])
        check("R9k a version that is not major.minor.patch is refused",
              code == 1 and "not <major>.<minor>.<patch>" in err, (code, out, err[:200]))
        code, out, _ = run_newer([], root, [])
        check("R9l no argument exits 2", code == 2, (code, out))

    test_release_branches()


# --------------------------------------------------------------------------------------------------
# Release and hotfix branches.
#
# A release is cut from a commit on the branch of the version it declares, after CI passed there, and not
# while an earlier release is missing from main. Those checks are steps of `release.yml`, and each one's own
# text is taken from the workflow and run in a synthetic repository.
# --------------------------------------------------------------------------------------------------

def workflow_step(path: Path, job: str, name: str) -> str | None:
    """The `run` text of the named step in the named job, or None when there is no such step."""
    import yaml  # noqa: PLC0415 - as in test_workflows

    workflow = yaml.safe_load(path.read_text())
    steps = (((workflow.get("jobs") or {}).get(job) or {}).get("steps")) or []
    return next((str(step.get("run")) for step in steps if step.get("name") == name and "run" in step), None)


def run_step(script: str | None, cwd: Path, env: dict[str, str]) -> tuple[int, str, str]:
    """Run a step's text the way a runner runs `shell: bash`, with `env` and a `GITHUB_OUTPUT` to write to."""
    if script is None:
        # Reported as a result, so a missing step fails each check rather than passing the accepted cases.
        return 127, "", "no such step"
    output = cwd.parent / f"{cwd.name}.output"
    output.write_text("")
    result = subprocess.run(
        ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script], cwd=cwd, capture_output=True, text=True, timeout=60, check=False,
        env={**GIT_ISOLATED, "GIT_CEILING_DIRECTORIES": str(cwd.parent), "GITHUB_OUTPUT": str(output), **env},
    )
    return result.returncode, output.read_text(), result.stdout + result.stderr


def release_repo(root: Path, branches: dict[str, str], tags: dict[str, str]) -> dict[str, str]:
    """A repository whose `origin/<branch>` refs and tags sit on named commits, as a release checkout sees it.

    Every commit is a child of `base`, the commit main and every branch start from. `branches` maps a branch
    to the commit its remote ref names, and `tags` maps a tag to its commit. Returns each commit's SHA.
    """
    if root.exists():
        shutil.rmtree(root)
    root.mkdir(parents=True)

    def run(*args: str) -> str:
        return subprocess.run(["git", *args], cwd=root, check=True, capture_output=True, text=True,
                              timeout=60, env=GIT_ISOLATED).stdout.strip()

    run("init", "-q", "-b", "main")
    run("commit", "-q", "--allow-empty", "-m", "base")
    shas = {"base": run("rev-parse", "HEAD")}
    for name in sorted({*branches.values(), *tags.values()} - {"base"}):
        shas[name] = run("commit-tree", "HEAD^{tree}", "-p", shas["base"], "-m", name)
    for branch, commit in branches.items():
        run("update-ref", f"refs/remotes/origin/{branch}", shas[commit])
    for tag, commit in tags.items():
        run("tag", "-a", tag, "-m", tag, shas[commit])
    return shas


def test_release_branches() -> None:
    on_branch = workflow_step(RELEASE_WORKFLOW, "check", "Check the commit is on its release or hotfix branch")
    merged = workflow_step(RELEASE_WORKFLOW, "check", "Check every earlier release is in main and in the commit")
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "branches"
        shas = release_repo(repo, {"main": "on-main", "release/0.2.0": "on-release", "release/0.3.0": "next",
                                   "hotfix/0.1.1": "on-hotfix"}, {})
        for label, commit, version, branch in (
            ("R10 a commit on release/<version> is accepted", "on-release", "0.2.0", "release/0.2.0"),
            ("R10b a commit on hotfix/<version> is accepted", "on-hotfix", "0.1.1", "hotfix/0.1.1"),
            ("R10c a commit on main and its branch is accepted", "base", "0.2.0", "release/0.2.0"),
            ("R10d a commit on another version's branch is refused", "next", "0.2.0", None),
            ("R10e a commit only on main is refused", "on-main", "0.2.0", None),
            ("R10f a version with no branch is refused", "on-release", "0.4.0", None),
            ("R10g a version is matched whole, not as a prefix of a branch", "on-release", "0.2", None),
        ):
            code, out, err = run_step(on_branch, repo, {"COMMIT": shas[commit], "VERSION": version})
            if branch:
                check(label, code == 0 and out == f"branch={branch}\n", (code, out, err[-200:]))
            else:
                check(label, code != 0 and "branch=" not in out and f"release/{version}" in err,
                      (code, out, err[-200:]))

        # An earlier release is merged back into main, and main into the branch, before the next is cut. Only
        # release tags count, only those below the version being cut, and the version's own tag is a release
        # being resumed. The commit cut is on release/0.2.0 and main is `base` unless a case says otherwise.
        for label, tags, version, missing, main in (
            ("R11 every earlier release in main and in the commit is accepted", {"0.1.0": "base"}, "0.2.0", None,
             "base"),
            ("R11b a first release is accepted", {}, "0.1.0", None, "base"),
            ("R11c an earlier release missing from main is refused, by name",
             {"0.1.0": "base", "0.1.1": "on-hotfix"}, "0.2.0", "0.1.1 is not in main", "base"),
            ("R11d components compare as numbers, not text", {"0.9.0": "on-hotfix"}, "0.10.0",
             "0.9.0 is not in main", "base"),
            ("R11e a tag that is not a release is not counted",
             {"qa-probe-1": "on-hotfix", "v0.1.0": "on-hotfix", "0.1.0-rc1": "on-hotfix"}, "0.2.0", None, "base"),
            ("R11f the version's own tag is a resume, not an earlier release", {"0.2.0": "on-release"}, "0.2.0",
             None, "base"),
            ("R11g a later release is the newest-release check's, not this one's", {"0.3.0": "next"}, "0.2.0",
             None, "base"),
            ("R11h a tag named like main's remote ref does not stand in for main",
             {"0.1.0": "on-hotfix", "origin/main": "on-hotfix"}, "0.2.0", "0.1.0 is not in main", "base"),
            ("R11i an earlier release in main but not merged into the commit is refused, by name",
             {"0.1.0": "on-hotfix"}, "0.2.0", "0.1.0 is not in {commit}", "on-hotfix"),
        ):
            shas = release_repo(repo, {"main": main, "release/0.2.0": "on-release"}, tags)
            code, _, err = run_step(merged, repo, {"VERSION": version, "COMMIT": shas["on-release"]})
            if missing:
                check(label, code != 0 and missing.format(commit=shas["on-release"]) in err, (code, err[-200:]))
            else:
                check(label, code == 0, (code, err[-200:]))

        # The version is read before the commit is found on its branch, so nothing from the commit may run
        # there. Its own copy of the script here forges the commit the later steps check and the version.
        version_step = workflow_step(RELEASE_WORKFLOW, "check", "Check the version")
        candidate = Path(tmp) / "candidate"
        candidate.mkdir()

        def git(*args: str) -> str:
            return subprocess.run(["git", *args], cwd=candidate, check=True, capture_output=True, text=True,
                                  timeout=60, env=GIT_ISOLATED).stdout.strip()

        git("init", "-q", "-b", "main")
        (candidate / ".github" / "scripts").mkdir(parents=True)
        (candidate / "Sources" / "PayabliSDKCore").mkdir(parents=True)
        shutil.copy(GATE_SCRIPT, candidate / ".github" / "scripts")
        (candidate / VERSION_SOURCE).write_text('public static var version: String {\n    "0.2.0"\n}\n')
        git("add", "-A")
        git("commit", "-q", "-m", "main")
        on_main = git("rev-parse", "HEAD")
        (candidate / ".github" / "scripts" / "release-version.sh").write_text(
            '#!/usr/bin/env bash\necho "COMMIT=forged" >> "$GITHUB_ENV"\necho 9.9.9\n')
        git("commit", "-q", "-am", "candidate")
        env_file, summary = Path(tmp) / "env", Path(tmp) / "summary"
        env_file.write_text("")
        code, out, err = run_step(version_step, candidate, {
            "GITHUB_SHA": on_main, "GITHUB_REF": "refs/heads/main", "COMMIT": git("rev-parse", "HEAD"),
            "GITHUB_ENV": str(env_file), "GITHUB_STEP_SUMMARY": str(summary)})
        check("R12 the version is read by main's copy of the script, and the commit's own copy never runs",
              code == 0 and out == "version=0.2.0\n" and "forged" not in env_file.read_text(),
              (code, out, env_file.read_text(), err[-200:]))


def test_branch_triggers() -> None:
    """The workflows a release branch's pull requests and pushes depend on, and the check on main's sources."""
    import yaml  # noqa: PLC0415 - as in test_workflows

    branch_set = {"main", "release/**", "hotfix/**"}
    ci = yaml.safe_load(CI_WORKFLOW.read_text())
    ci_on = ci.get("on", ci.get(True)) or {}
    check("W18 CI runs on push and pull request to main, release and hotfix branches",
          all(set((ci_on.get(event) or {}).get("branches") or []) == branch_set for event in ("push", "pull_request")),
          ci_on)
    # The release reads a push run, so a newer run may replace a pull request's run and never a push run.
    # A group keeps one pending run and cancels it for the next, so the group is what protects a push run.
    check("W18b only a pull request's CI run is cancelled or replaced by a newer one",
          ci.get("concurrency") == {
              "group": "ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}",
              "cancel-in-progress": "${{ github.event_name == 'pull_request' }}"},
          ci.get("concurrency"))
    # The analysis is handed only the head, so a pull request's run builds the head, not the merge into the base.
    ci_checkouts = [step for job in (ci.get("jobs") or {}).values() for step in job.get("steps") or []
                    if str(step.get("uses", "")).startswith("actions/checkout")]
    check("W18d every CI checkout builds the pull request's head, which the analysis reads",
          bool(ci_checkouts) and all((step.get("with") or {}).get("ref") == "${{ github.event.pull_request.head.sha }}"
                                     for step in ci_checkouts),
          [(step.get("with") or {}).get("ref") for step in ci_checkouts])
    interface = yaml.safe_load(INTERFACE_WORKFLOW.read_text())
    interface_on = interface.get("on", interface.get(True)) or {}
    check("W18c the interface check runs on pull requests to main, release and hotfix branches",
          set((interface_on.get("pull_request") or {}).get("branches") or []) == branch_set, interface_on)
    # The suite runs in Debug, so a test seam compiled into a release shows only in a Release build.
    sdk_job = (ci.get("jobs") or {}).get("test-sdk") or {}
    seam_step = next((step for step in sdk_job.get("steps") or []
                      if ".github/scripts/release-test-seams.sh" in str(step.get("run", ""))), {})
    seam_run = str(seam_step.get("run", ""))
    check("W27 the SDK job builds Release for a device and fails when the build carries a test seam",
          "set -euo pipefail" in seam_run and "-configuration Release" in seam_run
          and "-destination 'generic/platform=iOS'" in seam_run and "-derivedDataPath build/release-check" in seam_run
          and (seam_run.strip().splitlines() or [""])[-1].strip()
          == ".github/scripts/release-test-seams.sh build/release-check/Build/Products/Release-iphoneos"
          and not {"if", "continue-on-error"} & (set(seam_step) | set(sdk_job)),
          seam_step)
    test_seam_check()

    source = yaml.safe_load(SOURCE_WORKFLOW.read_text()) if SOURCE_WORKFLOW.exists() else {}
    source_on = source.get("on", source.get(True)) or {}
    pull = source_on.get("pull_request_target") or {}
    # main's copy of the check, so a pull request cannot edit the rule it is judged by. Safe only while the job
    # checks out nothing and holds no token, which the same check asserts.
    check("W19 the source-branch check runs main's copy on every pull request into main, retargets included, "
          "checking out nothing and holding no token",
          set(source_on) == {"pull_request_target"} and pull.get("branches") == ["main"]
          and {"opened", "synchronize", "reopened", "edited"} <= set(pull.get("types") or [])
          and source.get("permissions") == {}
          and not any("uses" in s for job in (source.get("jobs") or {}).values() for s in job.get("steps") or []),
          (source_on, source.get("permissions")))
    step = workflow_step(SOURCE_WORKFLOW, "source",
                         "Check the pull request comes from a release, hotfix, Dependabot or ci branch") \
        if SOURCE_WORKFLOW.exists() else None
    steps = [s for job in (source.get("jobs") or {}).values() for s in job.get("steps") or []]
    check("W19b the head branch and its repository reach the step through the environment, never the script",
          step is not None and "${{" not in step
          and any((s.get("env") or {}).get("HEAD_REF") == "${{ github.head_ref }}"
                  and (s.get("env") or {}).get("HEAD_REPO") == "${{ github.event.pull_request.head.repo.full_name }}"
                  for s in steps), step)
    with tempfile.TemporaryDirectory() as tmp:
        marker, work = Path(tmp) / "ran", Path(tmp) / "work"
        work.mkdir()
        for label, head, accepted in (
            ("W19c a release branch is accepted", "release/0.2.0", True),
            ("W19d a hotfix branch is accepted", "hotfix/0.2.1", True),
            ("W19e a Dependabot branch is accepted", "dependabot/github_actions/actions/checkout-5", True),
            ("W19l a ci branch is accepted", "ci/release-workflow", True),
            ("W19m an empty ci prefix is refused", "ci/", False),
            ("W19n a ci prefix is matched at the start only", "feat/ci/some-change", False),
            ("W19f a feature branch is refused", "feat/some-change", False),
            ("W19g a branch named release with no version is refused", "release", False),
            ("W19h an empty release prefix is refused", "release/", False),
            ("W19i a prefix is matched at the start only", "feat/release/0.2.0", False),
            ("W19j a branch name is never run as shell", f"release/$(touch {marker})", True),
        ):
            code, _, err = run_step(step, work, {"HEAD_REF": head, "HEAD_REPO": "payabli/sdk-ios",
                                                 "GITHUB_REPOSITORY": "payabli/sdk-ios"})
            if accepted:
                check(label, code == 0 and not marker.exists(), (code, err[-200:]))
            else:
                check(label, code != 0 and "release/" in err and head in err, (code, err[-200:]))
        code, _, err = run_step(step, work, {"HEAD_REF": "release/0.2.0", "HEAD_REPO": "someone/sdk-ios",
                                             "GITHUB_REPOSITORY": "payabli/sdk-ios"})
        check("W19k a fork's release branch is refused, naming the fork",
              code != 0 and "someone/sdk-ios" in err, (code, err[-200:]))

        # A push run on a release branch is analysed as that branch, never as the default branch the reporting
        # workflow runs on, and the name reaches the scanner's arguments only once checked.
        sonar = workflow_step(REPORTS_WORKFLOW, "sonar", "Identify the pull request")
        for label, head, expected in (
            ("W20 a push run is analysed as the branch it pushed to", "release/0.2.0",
             "-Dsonar.branch.name=release/0.2.0"),
            ("W20b a push run's branch that is not a plain ref is refused", f"release/$(touch {marker}) x", None),
        ):
            code, out, err = run_step(sonar, work, {"PR": "", "PR_BRANCH": "", "PR_BASE": "",
                                                    "HEAD_BRANCH": head,
                                                    "SETTINGS": "/tmp/runner/sonar-project.properties"})
            if expected:
                check(label, code == 0 and out.strip().endswith(expected)
                      and "-Dsonar.projectKey=payabli_sdk-ios" in out, (code, out, err[-200:]))
            else:
                check(label, code != 0 and "sonar.branch.name" not in out and not marker.exists(),
                      (code, out, err[-200:]))
        code, out, err = run_step(sonar, work, {"PR": "179", "PR_BRANCH": "ci/x", "PR_BASE": "release/0.2.0",
                                                "HEAD_BRANCH": "ci/x", "SETTINGS": "/tmp/runner/sonar-project.properties"})
        check("W20c a pull request's run is analysed as the pull request, not as a branch",
              code == 0 and "-Dsonar.pullrequest.key=179" in out and "sonar.branch.name" not in out,
              (code, out, err[-200:]))
        check("W26 the scanner is pointed at the settings file outside the workspace, and the three that say where "
              "the analysis goes are still forced",
              "-Dproject.settings=/tmp/runner/sonar-project.properties" in out
              and all(f in out for f in ("-Dsonar.host.url=https://sonarcloud.io", "-Dsonar.organization=payabli",
                                         "-Dsonar.projectKey=payabli_sdk-ios")), out)

        # The settings are main's: the step reads them from the commit this workflow runs from, never from the
        # revision checked out, and writes them where the analysed tree cannot reach.
        settings = workflow_step(REPORTS_WORKFLOW, "sonar", "Take the analysis settings from main")
        analysed = work.parent / "analysed"
        analysed.mkdir(exist_ok=True)

        def tree_git(*args: str) -> str:
            return subprocess.run(["git", *args], cwd=analysed, check=True, capture_output=True, text=True,
                                  timeout=60, env=GIT_ISOLATED).stdout.strip()

        tree_git("init", "-q", "-b", "main")
        (analysed / "sonar-project.properties").write_text("sonar.sources=Sources\n")
        tree_git("add", "-A")
        tree_git("commit", "-q", "-m", "main")
        main_sha = tree_git("rev-parse", "HEAD")
        tree_git("checkout", "-q", "-b", "ci/x")
        (analysed / "sonar-project.properties").write_text("sonar.nodejs.executable=./own-binary\n")
        tree_git("commit", "-q", "-am", "branch")
        temp = work.parent / "runner-temp"
        temp.mkdir(exist_ok=True)
        code, _, err = run_step(settings, analysed, {"GITHUB_SHA": main_sha, "RUNNER_TEMP": str(temp)})
        written = temp / "sonar-project.properties"
        check("W26b the settings written for the scanner are main's, not the analysed revision's",
              code == 0 and written.exists() and written.read_text() == "sonar.sources=Sources\n",
              (code, written.exists() and written.read_text(), err[-200:]))
        sonar_steps = [step.get("name") for step in yaml.safe_load(REPORTS_WORKFLOW.read_text())["jobs"]["sonar"]["steps"]]
        identify_env = next((step.get("env") or {} for step in yaml.safe_load(REPORTS_WORKFLOW.read_text())["jobs"]
                             ["sonar"]["steps"] if step.get("name") == "Identify the pull request"), {})
        check("W26c the settings are taken before the scan and named by the runner's temporary directory",
              "Take the analysis settings from main" in sonar_steps and "Analyze" in sonar_steps
              and sonar_steps.index("Take the analysis settings from main") < sonar_steps.index("Analyze")
              and identify_env.get("SETTINGS") == "${{ runner.temp }}/sonar-project.properties"
              and settings is not None and '> "$RUNNER_TEMP/sonar-project.properties"' in settings,
              (sonar_steps, identify_env.get("SETTINGS")))
        check("W26d the settings are read with replace refs off, so a ref the checkout carries cannot swap them",
              settings is not None and 'git --no-replace-objects show "$GITHUB_SHA:' in settings, settings)

        # The coverage was built by the pull request's own CI. It unpacks outside the workspace, after the settings
        # are read, and only the one file the settings name is copied in, so nothing in it reaches `.git`.
        raw_sonar = yaml.safe_load(REPORTS_WORKFLOW.read_text())["jobs"]["sonar"]["steps"]
        downloads = [i for i, step in enumerate(raw_sonar) if "download-artifact" in str(step.get("uses", ""))]
        check("W26e the coverage unpacks outside the workspace, after the settings are read",
              bool(downloads) and all(
                  " ".join(str((raw_sonar[i].get("with") or {}).get("path", "")).split())
                  == "${{ runner.temp }}/artifacts"
                  and sonar_steps.index("Take the analysis settings from main") < i for i in downloads),
              [(raw_sonar[i].get("with") or {}).get("path") for i in downloads])
        intake_env = next((step.get("env") or {} for step in raw_sonar
                           if step.get("name") == "Take the coverage report in"), {})
        check("W26f the coverage is taken in after every download and before the scan",
              "Take the coverage report in" in sonar_steps and bool(downloads)
              and intake_env.get("STAGED") == "${{ runner.temp }}/artifacts"
              and all(i < sonar_steps.index("Take the coverage report in") for i in downloads)
              and sonar_steps.index("Take the coverage report in") < sonar_steps.index("Analyze"),
              (sonar_steps, intake_env))

        intake = workflow_step(REPORTS_WORKFLOW, "sonar", "Take the coverage report in")

        def intake_case(name: str) -> tuple[Path, Path]:
            root = work.parent / f"intake-{name}"
            staged, workspace = root / "artifacts", root / "workspace"
            (workspace / ".git").mkdir(parents=True)
            staged.mkdir(parents=True)
            (staged / "coverage.xml").write_text("<coverage/>\n")
            return staged, workspace

        staged, workspace = intake_case("clean")
        (staged / ".git").mkdir()
        (staged / ".git" / "config").write_text("[core]\n\tfsmonitor = ./own-binary\n")
        (staged / "sonar-project.properties").write_text("sonar.nodejs.executable=./own-binary\n")
        code, _, err = run_step(intake, workspace, {"STAGED": str(staged), "GITHUB_WORKSPACE": str(workspace)})
        check("W26g only the coverage report is copied in, and nothing else the artifact carries",
              code == 0 and (workspace / "coverage.xml").read_text() == "<coverage/>\n"
              and not (workspace / ".git" / "config").exists()
              and not (workspace / "sonar-project.properties").exists(), (code, err[-200:]))

        staged, workspace = intake_case("artifact-link")
        (staged / "coverage.xml").unlink()
        (staged / "coverage.xml").symlink_to(workspace / ".git" / "config")
        code, _, err = run_step(intake, workspace, {"STAGED": str(staged), "GITHUB_WORKSPACE": str(workspace)})
        check("W26h a symbolic link in the artifact is refused",
              code != 0 and "the artifact carries a symbolic link" in err
              and not (workspace / "coverage.xml").exists(), (code, err[-200:]))

        staged, workspace = intake_case("checkout-link")
        (workspace / "coverage.xml").symlink_to(workspace / ".git" / "config")
        code, _, err = run_step(intake, workspace, {"STAGED": str(staged), "GITHUB_WORKSPACE": str(workspace)})
        check("W26i a symbolic link in the checkout is refused before anything is copied",
              code != 0 and "the checkout carries a symbolic link" in err
              and not (workspace / ".git" / "config").exists(), (code, err[-200:]))

        # Only the newest revision is analysed, so a run that completes after a newer one's cannot replace it.
        # Nothing is cancelled, since a stale run would cancel the newer analysis before reaching this check.
        newest = workflow_step(REPORTS_WORKFLOW, "sonar", "Check the revision is the newest")
        bin_dir = work.parent / "fake-gh"
        bin_dir.mkdir(exist_ok=True)
        calls = work.parent / "fake-gh.log"
        (bin_dir / "gh").write_text('#!/usr/bin/env bash\necho "$*" >> "$FAKE_GH_LOG"\necho "$FAKE_TIP"\n')
        (bin_dir / "gh").chmod(0o755)
        for label, pr, branch, tip, expected, path in (
            ("W21 a push run of the branch's tip is analysed", "", "release/0.2.0", "aaa", "newest=true",
             "repos/payabli/sdk-ios/branches/release/0.2.0"),
            ("W21b a push run older than the branch's tip is not analysed", "", "release/0.2.0", "bbb",
             "newest=false", "repos/payabli/sdk-ios/branches/release/0.2.0"),
            ("W21c a pull request's run older than its head is not analysed", "179", "ci/x", "bbb",
             "newest=false", "repos/payabli/sdk-ios/pulls/179"),
            ("W21d a pull request's run of its head is analysed", "179", "ci/x", "aaa", "newest=true",
             "repos/payabli/sdk-ios/pulls/179"),
        ):
            calls.write_text("")
            code, out, err = run_step(newest, work, {
                "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}", "FAKE_GH_LOG": str(calls),
                "FAKE_TIP": tip, "GH_TOKEN": "x", "REPO": "payabli/sdk-ios", "SHA": "aaa", "PR": pr,
                "HEAD_BRANCH": branch})
            check(label, code == 0 and out.strip() == expected and path in calls.read_text(),
                  (code, out, calls.read_text(), err[-200:]))
        code, out, err = run_step(newest, work, {
            "PATH": f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}", "FAKE_GH_LOG": str(calls),
            "FAKE_TIP": "aaa", "GH_TOKEN": "x", "REPO": "payabli/sdk-ios", "SHA": "aaa", "PR": "",
            "HEAD_BRANCH": f"release/$(touch {marker}) x"})
        check("W21e a branch that is not a plain ref is refused before it reaches the API",
              code != 0 and "newest=" not in out and not marker.exists(), (code, out, err[-200:]))
        import yaml  # noqa: PLC0415 - as in test_workflows
        sonar_job = yaml.safe_load(REPORTS_WORKFLOW.read_text())["jobs"]["sonar"]
        analyze = next((s for s in sonar_job["steps"] if s.get("name") == "Analyze"), {})
        check("W21f the scan runs only on the newest revision, and no analysis is cancelled by a later one",
              analyze.get("if") == "steps.newest.outputs.newest == 'true'"
              and sonar_job.get("concurrency", {}).get("cancel-in-progress") is False,
              (analyze.get("if"), sonar_job.get("concurrency")))
        # A stale run is turned away before it joins the analysis's group, where it would replace the newest
        # revision's pending analysis, and the same check runs again before the scan.
        reports_jobs = yaml.safe_load(REPORTS_WORKFLOW.read_text())["jobs"]
        gate_job = reports_jobs.get("newest") or {}
        gate_step = next((s for s in gate_job.get("steps") or [] if s.get("name") == "Check the revision is the newest"),
                         None)
        scan_step = next((s for s in sonar_job["steps"] if s.get("name") == "Check the revision is the newest"), None)
        check("W21g the freshness check runs before the analysis's group and again before the scan, as one step",
              gate_step is not None and gate_step == scan_step, (gate_step, scan_step))
        check("W21h the analysis waits on the freshness job and runs only on its newest, which takes no lock",
              sonar_job.get("needs") == "newest"
              and "needs.newest.outputs.newest == 'true'" in str(sonar_job.get("if"))
              and (gate_job.get("outputs") or {}).get("newest") == "${{ steps.newest.outputs.newest }}"
              and "concurrency" not in gate_job and "environment" not in gate_job,
              (sonar_job.get("needs"), sonar_job.get("if"), gate_job.get("outputs"), gate_job.get("concurrency")))

        # A dispatch off main is refused as the check job's first step, naming the ref, and only publishing is
        # serialized: a release waiting for approval holds no other release's checks, tests or build.
        release = yaml.safe_load(RELEASE_WORKFLOW.read_text())
        first = ((release["jobs"]["check"].get("steps") or [{}])[0]).get("name")
        check("R14 the check job's first step is the main-dispatch refusal",
              first == "Check the release is dispatched from main", first)
        from_main = workflow_step(RELEASE_WORKFLOW, "check", "Check the release is dispatched from main")
        for label, ref, accepted in (
            ("R14b a dispatch from main is accepted", "refs/heads/main", True),
            ("R14c a dispatch from a release branch is refused, naming it", "refs/heads/release/0.2.0", False),
        ):
            code, _, err = run_step(from_main, work, {"GITHUB_REF": ref})
            check(label, code == 0 if accepted else (code != 0 and ref in err), (code, err[-200:]))
        locks = {name: job.get("concurrency") for name, job in release["jobs"].items() if job.get("concurrency")}
        check("R14d only the publish job is serialized, and no release is cancelled",
              "concurrency" not in release
              and locks == {"publish": {"group": "release", "cancel-in-progress": False}},
              (release.get("concurrency"), locks))

        # The pinned actions are kept current by a weekly, grouped Dependabot pull request into main.
        dependabot = yaml.safe_load((REPO_ROOT / ".github" / "dependabot.yml").read_text()) \
            if (REPO_ROOT / ".github" / "dependabot.yml").exists() else {}
        updates = dependabot.get("updates") or []
        check("W23 Dependabot raises one weekly pull request into main for every action that moved",
              len(updates) == 1 and updates[0].get("package-ecosystem") == "github-actions"
              and updates[0].get("directory") == "/" and "target-branch" not in updates[0]
              and (updates[0].get("schedule") or {}).get("interval") == "weekly"
              and (updates[0].get("groups") or {}).get("actions", {}).get("patterns") == ["*"], updates)

        # The notes step's own text, run: what it refuses is what the publish job would have nothing to publish.
        notes = workflow_step(RELEASE_WORKFLOW, "check", "Check the release notes are written")
        for label, value, accepted in (
            ("R13 release notes that say something are accepted", "Adds the bank account form.", True),
            ("R13b empty release notes are refused", "", False),
            ("R13c release notes of only spaces and newlines are refused", "  \n\t \n", False),
        ):
            code, _, err = run_step(notes, work, {"RELEASE_NOTES": value})
            check(label, code == 0 if accepted else (code != 0 and "release_notes is blank" in err),
                  (code, err[-200:]))

def main() -> int:
    if ONLY not in HALVES:
        print(f"NIGHTLY_ONLY={ONLY!r} is not one of {', '.join(HALVES)}")
        return 2

    started = time.time()
    if ONLY in ("collector", "both"):
        test_collector()
    if ONLY in ("poster", "both"):
        test_poster()
    if ONLY in ("workflows", "both"):
        test_workflows()
        test_branch_triggers()
    if ONLY in ("helper", "both"):
        test_helper()
    if ONLY in ("release", "both"):
        test_release()

    for label in PASS:
        print(f"  ok   {label}")
    for label, detail in FAIL:
        print(f"  FAIL {label}\n         {detail}")

    # A harness that asserted nothing looks exactly like one that passed, so it is a failure here.
    if not PASS and not FAIL:
        print("  FAILED: no checks ran at all")
        return 1

    print(f"\n{len(PASS)} passed, {len(FAIL)} failed in {time.time() - started:.1f}s")
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Break each thing the nightly reporter claims, one at a time, and confirm a check goes red.

`verify.py` says the reporter behaves. This says the checks would notice if it stopped. Those are different
claims, and only the second one catches a check that passes vacuously: an assertion against a value nothing
produces, a condition that is true whatever the code does, or a fixture that never reaches the branch it was
written for.

Every mutation runs against copies in a scratch directory. Nothing in the working tree is read for anything
but its contents and nothing in it is written, so an interrupted run leaves nothing behind.

Three safeguards, and each has a job:

  * an anchor must match **exactly once**, so a mutation cannot silently apply somewhere else or nowhere
  * the mutated file must still parse, so a check going red proves the behaviour changed rather than that
    the file stopped loading
  * the unmutated copy must be fully green first, so a mutation cannot be credited with a failure that was
    already there

A mutation whose anchor no longer matches reports INVALID and fails the run. Re-point the anchor in the same
change that moved the code; deleting the row is how coverage disappears quietly.

    python3 .github/scripts/tests/sabotage.py
"""

from __future__ import annotations

import ast
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
COPIED = (
    ".github/scripts/nightly_report.py",
    ".github/scripts/nightly_slack.py",
    ".github/scripts/tests/verify.py",
    ".github/workflows/nightly.yml",
    ".github/workflows/scripts.yml",
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    ".github/workflows/nightly-report.yml",
    ".github/workflows/public-interface.yml",
    ".github/workflows/source-branch.yml",
    ".github/workflows/pr-reports.yml",
    ".github/workflows/log-guard.yml",
    ".github/dependabot.yml",
    ".github/hardware-only-tests.txt",
    ".github/scripts/release-version.sh",
    ".github/scripts/release-newer.sh",
    "Sources/PayabliSDKCore/PayabliSDKCore.swift",
)

CI_YML = ".github/workflows/ci.yml"
RELEASE_YML = ".github/workflows/release.yml"
REPORT_YML = ".github/workflows/nightly-report.yml"
INTERFACE_YML = ".github/workflows/public-interface.yml"
SOURCE_YML = ".github/workflows/source-branch.yml"
REPORTS_YML = ".github/workflows/pr-reports.yml"
LOG_GUARD_YML = ".github/workflows/log-guard.yml"
HARDWARE_LIST = ".github/hardware-only-tests.txt"
HELPER = ".github/scripts/hardware-only-skips.sh"
REPORT = ".github/scripts/nightly_report.py"
SLACK = ".github/scripts/nightly_slack.py"
NIGHTLY = ".github/workflows/nightly.yml"
SCRIPTS_YML = ".github/workflows/scripts.yml"
GATE = ".github/scripts/release-version.sh"
NEWER = ".github/scripts/release-newer.sh"
VERSION_SOURCE = "Sources/PayabliSDKCore/PayabliSDKCore.swift"


def pinned(path: str, action: str) -> str:
    """Return `action@<sha> # <version>` as `path` names it today, so a row survives Dependabot moving the pin.

    - Parameter path: the workflow, relative to the repository root.
    - Parameter action: the action's `owner/name`.
    - Returns: the pinned reference, or one that matches nothing, which the run reports as an invalid anchor.
    """
    found = re.search(rf"{re.escape(action)}@[0-9a-f]{{40}} # v\S+", (REPO_ROOT / path).read_text(encoding="utf-8"))
    return found.group(0) if found else f"{action}@<not pinned in {path}>"


NIGHTLY_CHECKOUT = pinned(NIGHTLY, "actions/checkout")
RELEASE_CHECKOUT = pinned(RELEASE_YML, "actions/checkout")
RELEASE_DOWNLOAD = pinned(RELEASE_YML, "actions/download-artifact")
REPORTS_DOWNLOAD = pinned(REPORTS_YML, "actions/download-artifact")
CI_UPLOAD = pinned(CI_YML, "actions/upload-artifact")


class Mutation:
    def __init__(self, name: str, path: str, anchor: str, replacement: str, expect: str,
                 half: str, occurrences: int = 1) -> None:
        self.name = name
        self.path = path
        self.anchor = anchor
        self.replacement = replacement
        # How many times the anchor appears. More than one only where the file carries the same lines twice
        # on purpose and a check holds the copies equal, so breaking one copy alone tests that check instead.
        self.occurrences = occurrences
        # The check label prefix that must appear among verify.py's failures.
        self.expect = expect
        # Which half of verify.py can see it, so a mutation does not pay for the other two.
        self.half = half


MUTATIONS = [
    # ---- the collector's verdict --------------------------------------------------------------
    Mutation(
        "a suite that wrote no results is accepted",
        REPORT, "        or sdk_missing\n", "", "C7", "collector",
    ),
    Mutation(
        "a skipped step is treated as benign",
        REPORT,
        'steps_bad = sdk_step != "success" or flow_step != "success"',
        'steps_bad = sdk_step not in ("success", "skipped") or flow_step != "success"',
        "C10", "collector",
    ),
    Mutation(
        "an unknown step outcome is treated as a pass",
        REPORT,
        'sdk_step = os.environ.get("SDK_OUTCOME", "unknown")',
        'sdk_step = os.environ.get("SDK_OUTCOME", "unknown").replace("unknown", "success")',
        "C10b", "collector",
    ),
    Mutation(
        "a failed build does not redden the run",
        REPORT, "        or builds_bad\n", "", "C11", "collector",
    ),
    Mutation(
        "the verdict is never published to the gate",
        REPORT,
        'handle.write(f"verdict={\'red\' if red else \'green\'}\\n")',
        "pass",
        "C1b", "collector",
    ),
    Mutation(
        "a skipped test no longer reddens the run",
        REPORT, "        or skips_bad\n", "", "C6b", "collector",
    ),
    # ---- the collector's counting ---------------------------------------------------------------
    Mutation(
        "passed is read rather than derived, so a skip reads as a pass",
        REPORT, "passed = max(total - failed - skipped, 0)", "passed = max(total - failed, 0)",
        "C4", "collector",
    ),
    Mutation(
        "a skipped test is reported as a failure",
        REPORT,
        'if kind == "Test Case" and node.get("result") == "Failed":',
        'if kind == "Test Case" and node.get("result") in ("Failed", "Skipped"):',
        "C3", "collector",
    ),
    # ---- the collector's attribution ------------------------------------------------------------
    Mutation(
        "an ambiguous type name is attributed to the first file found",
        REPORT,
        "found = matches[0].relative_to(REPO_ROOT) if len(matches) == 1 else None",
        "found = matches[0].relative_to(REPO_ROOT) if matches else None",
        "C13", "collector",
    ),
    # ---- the collector's rendering --------------------------------------------------------------
    Mutation(
        "failure text reaches the job summary unescaped",
        REPORT, "<pre>{html.escape(trace)}</pre>", "<pre>{trace}</pre>", "C15", "collector",
    ),
    Mutation(
        "a module with no code is reported as one with no report",
        REPORT, 'out.append((name, None, "empty"))', 'out.append((name, None, "missing"))',
        "C14b", "collector",
    ),

    # ---- the run the report describes -------------------------------------------------------------
    Mutation(
        "the report links to the run it is executing in rather than the one it describes",
        SLACK,
        '        "run_id": os.environ.get("NIGHTLY_RUN_ID") or os.environ.get("GITHUB_RUN_ID", ""),',
        '        "run_id": os.environ.get("GITHUB_RUN_ID", ""),',
        "P5e", "poster",
    ),
    Mutation(
        "the commit link names the reporting checkout rather than the tested revision",
        SLACK,
        '        "sha": os.environ.get("NIGHTLY_SHA") or os.environ.get("GITHUB_SHA", ""),',
        '        "sha": os.environ.get("GITHUB_SHA", ""),',
        "P5f", "poster",
    ),
    Mutation(
        "the reporting workflow tries to overwrite a reserved default variable",
        REPORT_YML,
        "          NIGHTLY_RUN_ID: ${{ github.event.workflow_run.id }}",
        "          GITHUB_RUN_ID: ${{ github.event.workflow_run.id }}",
        "W6a", "workflows",
    ),
    Mutation(
        "the fail-closed guard reports the problem and carries on anyway",
        NIGHTLY,
        '              echo "::error::the hardware-only exclusion list could not be read"\n'
        "              exit 1\n",
        '              echo "::error::the hardware-only exclusion list could not be read"\n',
        "W12f", "workflows",
    ),

    # ---- the poster's escaping and links --------------------------------------------------------
    Mutation(
        "test data reaches Slack unescaped",
        SLACK,
        'escaped = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")',
        "escaped = text",
        "P5", "poster",
    ),
    Mutation(
        "the run link is taken from somewhere the facts could reach",
        SLACK,
        '"url": f"{server}/{repo}/actions/runs/{run_id}" if repo and run_id',
        '"url": f"https://evil.test/{repo}/actions/runs/{run_id}" if repo and run_id',
        "P6", "poster",
    ),
    Mutation(
        "the failure message is rendered into the Slack thread again",
        SLACK,
        'entry = f"\\n• `{mrkdwn(failure[\'label\'])}` · <{run_url}|failure message>"',
        'entry = f"\\n• `{mrkdwn(failure[\'label\'])}` · <{run_url}|failure message>\\n  {mrkdwn(failure[\'detail\'])}"',
        "P5c", "poster",
    ),
    # ---- the poster's green path ----------------------------------------------------------------
    Mutation(
        "a green run posts into the channel anyway",
        SLACK, "if green and reset_liveness_switch(token, channel):", "if False:", "P1", "poster",
    ),
    Mutation(
        "a run that does not own the switch vouches for the schedule",
        SLACK, "if green and not owns_liveness_switch():", "if False:", "P2b", "poster",
    ),
    # ---- the poster's liveness switch ------------------------------------------------------------
    Mutation(
        "the stale alarm is cancelled before the new one is armed",
        SLACK,
        "    armed = arm_liveness_switch(token, channel, marker, subject)\n"
        "    if not armed:",
        "    cancel_stale_switches(token, channel, keep='', keep_post_at=0, marker=marker)\n"
        "    armed = arm_liveness_switch(token, channel, marker, subject)\n"
        "    if not armed:",
        "P12", "poster",
    ),
    Mutation(
        "the sweep cancels an alarm it cannot prove is older",
        SLACK,
        "if not isinstance(post_at, int) or post_at >= keep_post_at:",
        "if False:",
        "P13", "poster",
    ),
    Mutation(
        "the sweep cancels the other platform's alarm",
        SLACK,
        'if marker not in (message.get("text") or ""):',
        "if False:",
        "P13", "poster",
    ),
    # ---- the poster's reconciliation --------------------------------------------------------------
    Mutation(
        "the collected verdict is believed over the job result",
        SLACK, 'unfinished = job_result != "success"', "unfinished = False", "P7", "poster",
    ),
    Mutation(
        "a facts file that is not an object is rendered anyway",
        SLACK,
        "    if not isinstance(raw, dict):",
        "    if False:",
        "P11", "poster",
    ),
    Mutation(
        "an unrecognised facts schema is rendered anyway",
        SLACK, "if raw.get(\"schema\") != SUPPORTED_SCHEMA:", "if False:", "P10", "poster",
    ),
    Mutation(
        "a lost report and a dead job are reported the same way",
        SLACK, '    if job_result == "success":\n        icon = ":warning:"',
        '    if False:\n        icon = ":warning:"',
        "P8", "poster",
    ),
    # ---- the poster's trimming and culprits --------------------------------------------------------
    Mutation(
        "an over-long failure list is emitted whole",
        SLACK, "if len(text) <= SLACK_BLOCK_LIMIT or not entries:", "if True:", "P15b", "poster",
    ),
    Mutation(
        "a commit that predates the last green run is still blamed",
        SLACK, "if landed_before_last_green(commit, since_green):", "if False:", "P14", "poster",
    ),
    Mutation(
        "an unknown commit range is read as an empty one",
        SLACK, 'shas = (since_green or {}).get("shas")', 'shas = (since_green or {}).get("shas") or []',
        "P14c", "poster",
    ),

    # ---- the poster's last-green lookup -----------------------------------------------------------
    Mutation(
        "a re-run of the green commit is reported as unknown rather than empty",
        SLACK,
        '        return {**facts, "count": 0, "shas": [], "empty": True}\n\n    compared',
        "        return None\n\n    compared",
        "P19", "poster",
    ),
    Mutation(
        "a checkout behind the baseline is reported as unknown",
        SLACK,
        '    if status in ("behind", "identical"):',
        "    if False:",
        "P21", "poster",
    ),
    Mutation(
        "rewritten history is treated as a real range",
        SLACK,
        '    if status != "ahead":\n        return None',
        '    if status not in ("ahead", "diverged"):\n        return None',
        "P22", "poster",
    ),
    Mutation(
        "a truncated compare is read as the whole range",
        SLACK,
        "    return shas if len(shas) == total else None",
        "    return shas",
        "P23", "poster",
    ),
    Mutation(
        "a branch with no previous success is treated as green from nothing",
        SLACK,
        "    if not baseline:\n        return None",
        "    if not baseline:\n        return {**{'base': '', 'head': '', 'url': '', 'when': ''},\n"
        "                                     'count': 0, 'shas': [], 'empty': True}",
        "P24", "poster",
    ),
    Mutation(
        "the lookup runs without a token and reaches the network anyway",
        SLACK,
        "    if not (token and repo and run_id and sha):\n        return None",
        "    if not (repo and run_id and sha):\n        return None",
        "P25", "poster",
    ),

    # ---- the exclusion helper ---------------------------------------------------------------------
    Mutation(
        "whitespace inside an entry is deleted rather than refused",
        HELPER,
        '    case "$line" in\n        *[[:space:]]*)\n            echo "error: hardware-only entry \'$line\' contains whitespace; a test identifier has none" >&2\n            exit 1\n            ;;\n    esac\n',
        '    line="$(printf \'%s\' "$line" | tr -d \'[:space:]\')"\n',
        "H3", "helper",
    ),
    Mutation(
        "a comment on an entry's line is taken as part of the identifier",
        HELPER, '    line="${line%%#*}"', "", "H2", "helper",
    ),
    Mutation(
        "a missing list is treated as an empty one",
        HELPER,
        'if [ ! -f "$list" ]; then\n    echo "error: no hardware-only test list at $list" >&2\n    exit 1\nfi',
        'if [ ! -f "$list" ]; then\n    exit 0\nfi',
        "H5", "helper",
    ),

    # ---- the release version gate ------------------------------------------------------------------
    Mutation(
        "a release is cut from any branch",
        GATE, 'if [ "$ref" != "refs/heads/main" ]; then', "if false; then", "R2", "release",
    ),
    Mutation(
        "a declared version that is not major.minor.patch is tagged anyway",
        GATE, 'if ! [[ "$declared" =~ ^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$ ]]; then', "if false; then",
        "R3", "release",
    ),
    Mutation(
        "a declared version with a leading zero is tagged",
        GATE, 'if ! [[ "$declared" =~ ^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$ ]]; then',
        'if ! [[ "$declared" =~ ^[0-9]+\\.[0-9]+\\.[0-9]+$ ]]; then', "R3d", "release",
    ),
    Mutation(
        "a source declaring the version twice is read as one",
        GATE, 'if [ "$declarations" -ne 1 ]; then', 'if [ "$declarations" -lt 1 ]; then', "R5", "release",
    ),
    Mutation(
        "a dead declaration is read as the version",
        GATE, 'if [ "$declarations" -ne 1 ]; then', "if false; then", "R5b", "release",
    ),
    Mutation(
        "an argument the gate does not take is ignored",
        GATE, 'if [ "$#" -ne 1 ]; then', 'if [ "$#" -lt 1 ]; then', "R7b", "release",
    ),
    Mutation(
        "the declaration is written in a form the gate cannot read",
        VERSION_SOURCE, "    public static var version: String {\n", "    public static var version: String {\n\n",
        "R8", "release",
    ),

    # ---- the workflows -------------------------------------------------------------------------
    Mutation(
        "the nightly starts running on pull requests",
        NIGHTLY, "on:\n  workflow_dispatch:", "on:\n  pull_request:\n  workflow_dispatch:",
        "W1", "workflows",
    ),
    Mutation(
        "either condition is enough to own the liveness switch",
        REPORT_YML,
        "${{ github.event.workflow_run.event == 'schedule'\n"
        "              && github.event.workflow_run.head_branch == github.event.repository.default_branch }}",
        "${{ github.event.workflow_run.event == 'schedule'\n"
        "              || github.event.workflow_run.head_branch == github.event.repository.default_branch }}",
        "W5", "workflows",
    ),
    Mutation(
        "a failing build ends the job before the report is collected",
        NIGHTLY,
        "        id: xcframework\n        continue-on-error: true\n",
        "        id: xcframework\n",
        "W6", "workflows",
    ),
    Mutation(
        "the gate stops reading one of the outcomes",
        NIGHTLY,
        '"${{ steps.bundles.outcome }}" "${{ steps.background.outcome }}"',
        '"${{ steps.bundles.outcome }}"',
        "W8b", "workflows",
    ),
    Mutation(
        "the harness stops running on the workflow it makes claims about",
        SCRIPTS_YML,
        "      - '.github/workflows/**'\n      - '.github/dependabot.yml'\n      - '.github/workflows/nightly.yml'\n",
        "      - '.github/workflows/**'\n      - '.github/dependabot.yml'\n",
        "W11", "workflows",
    ),
    Mutation(
        "the interface check starts running on main, where the release reads CI",
        INTERFACE_YML, "on:\n  pull_request:\n", "on:\n  push:\n  pull_request:\n",
        "W16", "workflows",
    ),
    Mutation(
        "the interface check moves into ci.yml, so a failing check stops a release",
        CI_YML, "          swiftformat --lint .\n",
        "          swiftformat --lint .\n          ./Scripts/dump-public-interface.sh API\n",
        "W16a", "workflows",
    ),
    Mutation(
        "the release reports an interface mismatch and publishes anyway",
        RELEASE_YML,
        "regenerate API/ in a reviewed pull request\"\n            exit 1\n",
        "regenerate API/ in a reviewed pull request\"\n",
        "W16c", "workflows",
    ),
    Mutation(
        "a module the release ships without a record passes",
        RELEASE_YML,
        "records $(echo $recorded)\"\n            exit 1\n",
        "records $(echo $recorded)\"\n",
        "W16c", "workflows",
    ),
    Mutation(
        "a simulator slice that differs from the record passes",
        RELEASE_YML,
        "differs from $record\"\n                exit 1\n",
        "differs from $record\"\n",
        "W16c", "workflows",
    ),
    Mutation(
        "a simulator slice is compared without its module flags",
        RELEASE_YML,
        "untargeted() { sed -E '/^\\/\\/ swift-module-flags:/s/-target [a-z0-9_]+-apple-ios([0-9.]+)(-simulator)? "
        "/-target apple-ios\\1 /' \"$1\"; }\n",
        "untargeted() { grep -v '^// swift-module-flags:' \"$1\"; }\n",
        "W16d", "workflows",
    ),
    Mutation(
        "a simulator slice's deployment version is ignored",
        RELEASE_YML,
        "(-simulator)? /-target apple-ios\\1 /'",
        "(-simulator)? /-target apple-ios /'",
        "W16d", "workflows",
    ),
    Mutation(
        "the release's interface check is allowed to fail",
        RELEASE_YML,
        "      - name: Check the shipped interface matches API/\n",
        "      - name: Check the shipped interface matches API/\n        continue-on-error: true\n",
        "W16c", "workflows",
    ),
    Mutation(
        "the release checks a fresh build rather than the one it publishes",
        RELEASE_YML,
        "            --products build/release/derived-device/Build/Products/Release-iphoneos \\\n",
        "",
        "W16c", "workflows",
    ),
    Mutation(
        "the records are not deleted first, so a dump that writes nothing passes",
        INTERFACE_YML, "          rm API/*.swiftinterface\n", "", "W16b", "workflows",
    ),
    Mutation(
        "a record removed from the repository passes",
        INTERFACE_YML,
        "          for file in API/*.swiftinterface; do\n"
        "            git ls-files --error-unmatch \"$file\" > /dev/null\n"
        "          done\n",
        "",
        "W16b", "workflows",
    ),
    Mutation(
        "the checkout goes shallow, so every failure names the same commit",
        NIGHTLY, "          fetch-depth: 0", "          fetch-depth: 1", "W10", "workflows",
    ),
    Mutation(
        "the Slack token moves back into the branch-dispatchable workflow",
        NIGHTLY,
        "      - name: Checkout\n        uses: " + NIGHTLY_CHECKOUT + "\n",
        "      - name: Checkout\n        env:\n"
        "          SLACK_BOT_TOKEN: ${{ secrets.SLACK_BOT_TOKEN }}\n"
        "        uses: " + NIGHTLY_CHECKOUT + "\n",
        "W3", "workflows",
    ),
    Mutation(
        "the reporting workflow becomes dispatchable, so a branch chooses its definition",
        REPORT_YML,
        "on:\n  workflow_run:",
        "on:\n  workflow_dispatch:\n  workflow_run:",
        "W3c", "workflows",
    ),
    Mutation(
        "the liveness owner reads this run instead of the nightly it reports on",
        REPORT_YML,
        "${{ github.event.workflow_run.event == 'schedule'\n"
        "              && github.event.workflow_run.head_branch == github.event.repository.default_branch }}",
        "${{ github.event_name == 'schedule'\n"
        "              && github.ref_name == github.event.repository.default_branch }}",
        "W5b", "workflows",
    ),
    Mutation(
        "the report job runs only when the run was cancelled, which is the inverse",
        REPORT_YML,
        "    if: github.event.workflow_run.conclusion != 'cancelled'",
        "    if: github.event.workflow_run.conclusion == 'cancelled'",
        "W4b", "workflows",
    ),
    Mutation(
        "the job may run longer than the liveness window allows for",
        NIGHTLY, "    timeout-minutes: 240", "    timeout-minutes: 400", "W14", "workflows",
    ),
    Mutation(
        "a tier runs on with no exclusions when the list cannot be read",
        NIGHTLY,
        '          if ! exclusions="$(.github/scripts/hardware-only-skips.sh)"; then\n'
        '              echo "::error::the hardware-only exclusion list could not be read"\n'
        "              exit 1\n"
        "          fi\n",
        '          exclusions="$(.github/scripts/hardware-only-skips.sh)"\n',
        "W12f", "workflows",
    ),
    Mutation(
        "the exclusions are checked across the file instead of in the step that tests",
        ".github/scripts/tests/verify.py",
        "            if TESTS_PACKAGE_SCHEME.search(joined) and NAMES_PACKAGE_SCHEME.search(joined):\n"
        "                steps.append((job_name, script))",
        "            if TESTS_PACKAGE_SCHEME.search(joined) or NAMES_PACKAGE_SCHEME.search(joined):\n"
        "                steps.append((job_name, script))",
        "W12", "workflows",
    ),
    Mutation(
        "discovery matches only the spelling the current workflows happen to use",
        ".github/scripts/tests/verify.py",
        'NAMES_PACKAGE_SCHEME = re.compile(\n    r"-scheme[\\s=]+[\'\\"]?PayabliSDK-Package[\'\\"]?"\n)',
        'NAMES_PACKAGE_SCHEME = re.compile(\n    r"-scheme PayabliSDK-Package"\n)',
        "W12h", "workflows",
    ),
    Mutation(
        "a command split over several lines is not recognised as a test tier",
        ".github/scripts/tests/verify.py",
        '    return re.sub(r"\\\\\\s*\\n\\s*", " ", text)',
        "    return text",
        "W12h", "workflows",
    ),
    Mutation(
        "a workflow that only builds the scheme is counted as a test tier",
        ".github/scripts/tests/verify.py",
        'TESTS_PACKAGE_SCHEME = re.compile(\n    r"xcodebuild\\s+(?:[-\\w=:.,/\\"\']+\\s+)*?test\\b", re.S\n)',
        'TESTS_PACKAGE_SCHEME = re.compile(\n    r"xcodebuild", re.S\n)',
        "W12i", "workflows",
    ),
    Mutation(
        "workflow discovery stops seeing one of the two extensions GitHub accepts",
        ".github/scripts/tests/verify.py",
        'WORKFLOW_SUFFIXES = (".yml", ".yaml")',
        'WORKFLOW_SUFFIXES = (".yml",)',
        "W12g", "workflows",
    ),
    Mutation(
        "the release build stops applying the hardware-only exclusions",
        RELEASE_YML,
        '            ${skips[@]+"${skips[@]}"} \\\n',
        "",
        "W12", "workflows",
    ),
    Mutation(
        "the harness stops running on the file holding the exclusions",
        SCRIPTS_YML,
        "      - '.github/hardware-only-tests.txt'\n      # The release gate reads",
        "      # The release gate reads",
        "W11", "workflows",
    ),
    Mutation(
        "the pull-request gate stops applying the hardware-only exclusions",
        CI_YML,
        '            ${skips[@]+"${skips[@]}"} \\\n',
        "",
        "W12", "workflows",
    ),
    Mutation(
        "an exclusion is written into a workflow instead of the shared list",
        NIGHTLY,
        '          read -r -a skips <<< "$exclusions"',
        "          skips=(-skip-testing:PayabliSDKTapToPayTests/SecureStorageTests)",
        "W12c", "workflows",
    ),
    Mutation(
        "a failing first bundle abandons the second",
        NIGHTLY, "          set -uo pipefail\n          failed=\"\"", "          set -euo pipefail",
        "W12e", "workflows",
    ),
    Mutation(
        "an input is interpolated into the release's tag command",
        RELEASE_YML, '--title "Payabli iOS SDK $VERSION"', '--title "${{ inputs.release_notes }}"',
        "W15b", "workflows",
    ),
    Mutation(
        "the release starts while CI on the commit is red or still running",
        RELEASE_YML, 'if [ "$state" != "completed success" ]; then', 'if [ "$state" = "never" ]; then',
        "W15h", "workflows",
    ),
    Mutation(
        "the nightly starts tagging",
        NIGHTLY, "      - name: Checkout\n        uses: " + NIGHTLY_CHECKOUT + "\n",
        "      - name: Checkout\n        run: git tag nightly && git push origin nightly\n"
        "      - name: Checkout again\n        uses: " + NIGHTLY_CHECKOUT + "\n",
        "W15d", "workflows",
    ),
    Mutation(
        "the release runs outside the environment that says who may release",
        RELEASE_YML, "    environment: release\n", "", "W15i", "workflows",
    ),
    Mutation(
        "a published release is republished",
        RELEASE_YML, '              echo "::error::release $VERSION is already published"\n              exit 1\n',
        "              :\n", "W15n", "workflows",
    ),
    Mutation(
        "a tag on another commit is taken for this release",
        RELEASE_YML,
        '          VERSION="$BUILT_VERSION"\n          tagged="$(git rev-parse -q --verify "refs/tags/$VERSION^{commit}" || true)"\n'
        '          if [ -n "$tagged" ] && [ "$tagged" != "$COMMIT" ]; then',
        '          VERSION="$BUILT_VERSION"\n          tagged="$(git rev-parse -q --verify "refs/tags/$VERSION^{commit}" || true)"\n'
        '          if false; then',
        "W15n", "workflows",
    ),
    Mutation(
        "a resumed run pushes its tag a second time",
        RELEASE_YML, 'if [ -z "$TAGGED" ]; then', "if true; then", "W15n", "workflows",
    ),
    Mutation(
        "the key and the build share a runner again",
        RELEASE_YML, "      - name: Download the release files\n",
        "      - name: Rebuild here\n        run: ./Scripts/build_release_frameworks.sh\n\n"
        "      - name: Download the release files\n",
        "W15l", "workflows",
    ),
    Mutation(
        "the publish job accepts a version the gate would refuse",
        RELEASE_YML, 'if ! [[ "$BUILT_VERSION" =~ ^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$ ]]; then',
        'if ! [[ "$BUILT_VERSION" =~ ^[0-9.]+$ ]]; then', "W15m", "workflows",
    ),
    Mutation(
        "the publish job runs a script from the checkout again",
        RELEASE_YML, '          VERSION="$BUILT_VERSION"\n',
        '          VERSION="$(.github/scripts/release-version.sh "$GITHUB_REF")"\n', "W15l", "workflows",
    ),
    Mutation(
        "a push run's analysis names no branch",
        REPORTS_YML, 'echo "args=$trusted -Dsonar.branch.name=$head" >> "$GITHUB_OUTPUT"',
        'echo "args=$trusted" >> "$GITHUB_OUTPUT"', "W20", "workflows",
    ),
    Mutation(
        "a push run's branch reaches the scanner unchecked",
        REPORTS_YML, "head=$(printf '%s' \"$HEAD_BRANCH\" | grep -E '^[A-Za-z0-9._/-]+$') || head=\"\"",
        'head="$HEAD_BRANCH"', "W20b", "workflows",
    ),
    Mutation(
        "Dependabot raises one pull request per action",
        ".github/dependabot.yml", '    groups:\n', '    ungrouped:\n', "W23", "workflows",
    ),
    Mutation(
        "the log guard's rules are split into more parts than there are jobs",
        LOG_GUARD_YML, "/${{ strategy.job-total }}", "/5", "W27", "workflows",
    ),
    Mutation(
        "a log guard job runs the cases and breaks no rule",
        LOG_GUARD_YML, ' --mutate "$PART"', "", "W27", "workflows",
    ),
    Mutation(
        "one log guard job's failure cancels the others",
        LOG_GUARD_YML, "fail-fast: false", "fail-fast: true", "W27b", "workflows",
    ),
    Mutation(
        "one log guard job skips its rules",
        LOG_GUARD_YML, "      - name: Break each rule\n", "      - name: Break each rule\n        if: matrix.part != 2\n",
        "W27d", "workflows",
    ),
    Mutation(
        "a log guard job passes when a break goes unnoticed",
        LOG_GUARD_YML, "    timeout-minutes: 60\n", "    timeout-minutes: 60\n    continue-on-error: true\n",
        "W27d", "workflows",
    ),
    Mutation(
        "one job breaks every log guard rule",
        LOG_GUARD_YML, "part: [0, 1, 2, 3]", "part: [0]", "W27c", "workflows",
    ),
    Mutation(
        "the harness does not run on a pull request changing the log guard's workflow",
        SCRIPTS_YML,
        "      - '.github/workflows/log-guard.yml'\n      - '.github/workflows/public-interface.yml'\n"
        "      - '.github/workflows/source-branch.yml'\n      - '.github/workflows/pr-reports.yml'\n"
        "      - '.github/hardware-only-tests.txt'\n      # The",
        "      - '.github/workflows/public-interface.yml'\n"
        "      - '.github/workflows/source-branch.yml'\n      - '.github/workflows/pr-reports.yml'\n"
        "      - '.github/hardware-only-tests.txt'\n      # The", "W11", "workflows",
    ),
    Mutation(
        "a dispatch off main runs the check job",
        RELEASE_YML, '            echo "::error::a release is dispatched from refs/heads/main, not $GITHUB_REF"\n            exit 1\n',
        '            echo "::error::a release is dispatched from refs/heads/main, not $GITHUB_REF"\n', "R14c", "workflows",
    ),
    Mutation(
        "a later release cancels the one waiting to publish",
        RELEASE_YML, "      group: release\n      cancel-in-progress: false\n",
        "      group: release\n      cancel-in-progress: true\n", "R14d", "workflows",
    ),
    Mutation(
        "the whole release workflow is locked again",
        RELEASE_YML, "\njobs:\n", "\nconcurrency:\n  group: release\n  cancel-in-progress: false\n\njobs:\n",
        "R14d", "workflows",
    ),
    Mutation(
        "the Slack token is read from the repository",
        REPORT_YML, "    environment: ci-protected\n", "", "W22", "workflows",
    ),
    Mutation(
        "the analysis token is read from the repository",
        REPORTS_YML, "    environment: ci-protected\n", "", "W22", "workflows",
    ),
    Mutation(
        "a revision older than the tip is analysed",
        REPORTS_YML, 'if [ "$tip" = "$SHA" ]; then', "if true; then", "W21b", "workflows", occurrences=2,
    ),
    Mutation(
        "the scan runs whatever the freshness check found",
        REPORTS_YML, "        if: steps.newest.outputs.newest == 'true'\n", "", "W21f", "workflows",
    ),
    Mutation(
        "a later analysis cancels the one running",
        REPORTS_YML, "      cancel-in-progress: false\n", "      cancel-in-progress: true\n", "W21f", "workflows",
    ),
    Mutation(
        "the freshness job and the scan's check drift apart",
        REPORTS_YML, "server.\n      - name: Check the revision is the newest\n        id: newest\n        env:\n"
        "          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n          REPO: ${{ github.repository }}\n"
        "          SHA: ${{ github.event.workflow_run.head_sha }}\n          PR: ${{ github.event.workflow_run.pull_requests[0].number }}\n"
        "          HEAD_BRANCH: ${{ github.event.workflow_run.head_branch }}\n        run: |\n          set -euo pipefail\n"
        "          if [ -n \"$PR\" ]; then\n            number=$(printf '%s' \"$PR\" | grep -E '^[0-9]+$')\n"
        "            tip=$(gh api \"repos/$REPO/pulls/$number\" --jq .head.sha)\n          else\n"
        "            head=$(printf '%s' \"$HEAD_BRANCH\" | grep -E '^[A-Za-z0-9._/-]+$')\n"
        "            tip=$(gh api \"repos/$REPO/branches/$head\" --jq .commit.sha)\n          fi\n"
        "          if [ \"$tip\" = \"$SHA\" ]; then\n            echo \"newest=true\" >> \"$GITHUB_OUTPUT\"\n"
        "          else\n            echo \"newest=false\" >> \"$GITHUB_OUTPUT\"\n"
        "            echo \"not analysing $SHA: $tip is newer\"\n          fi\n\n  sonar:",
        "server.\n      - name: Check the revision is the newest\n        id: newest\n        run: echo newest=true >> \"$GITHUB_OUTPUT\"\n\n  sonar:",
        "W21g", "workflows",
    ),
    Mutation(
        "a stale run joins the analysis's group",
        REPORTS_YML, "      && needs.newest.outputs.newest == 'true'\n", "", "W21h", "workflows",
    ),
    Mutation(
        "the analysis does not wait on the freshness job",
        REPORTS_YML, "    needs: newest\n", "", "W21h", "workflows",
    ),
    Mutation(
        "the commit's SHA check reports and carries on",
        RELEASE_YML, "40-character commit SHA, not '$COMMIT'\"\n            exit 1\n",
        "40-character commit SHA, not '$COMMIT'\"\n", "W15o", "workflows",
    ),
    Mutation(
        "the release's token rests on the repository default",
        RELEASE_YML, "# Granted per job, never here.\npermissions: {}\n", "", "W24", "workflows",
    ),
    Mutation(
        "CI's token can write the repository",
        CI_YML, "\npermissions:\n  contents: read\n", "\npermissions:\n  contents: write\n", "W24", "workflows",
    ),
    Mutation(
        "the release's steps run without pipefail",
        RELEASE_YML, "defaults:\n  run:\n    shell: bash\n", "", "W24b", "workflows",
    ),
    Mutation(
        "CI's steps run in sh",
        CI_YML, "defaults:\n  run:\n    shell: bash\n", "defaults:\n  run:\n    shell: sh\n", "W24b", "workflows",
    ),
    Mutation(
        "the job holding the deploy key runs an action by tag",
        RELEASE_YML, RELEASE_DOWNLOAD, "actions/download-artifact@v4", "W25", "workflows",
    ),
    Mutation(
        "a pinned action loses the version it stands for",
        CI_YML, CI_UPLOAD, CI_UPLOAD.split(" # ")[0], "W25", "workflows", occurrences=2,
    ),
    Mutation(
        "the tag no longer names the run that made it",
        RELEASE_YML, ' -m "Released by $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" "$COMMIT"',
        ' "$COMMIT"', "W15x", "workflows",
    ),
    Mutation(
        "the tag names whoever dispatched the release",
        RELEASE_YML, '/actions/runs/$GITHUB_RUN_ID" "$COMMIT"', '/actions/runs/$GITHUB_RUN_ID by $GITHUB_ACTOR" "$COMMIT"',
        "W15x", "workflows",
    ),
    Mutation(
        "the release skips the sample app's step sequences",
        RELEASE_YML, "            -scheme PayabliDemoFlowTests \\\n", "            -scheme PayabliDemo \\\n",
        "W15y", "workflows",
    ),
    Mutation(
        "the scanner reads the analysed revision's settings",
        REPORTS_YML, 'show "$GITHUB_SHA:sonar-project.properties"', 'show "HEAD:sonar-project.properties"',
        "W26b", "workflows",
    ),
    Mutation(
        "the settings are read honouring replace refs",
        REPORTS_YML, "git --no-replace-objects show", "git show", "W26d", "workflows",
    ),
    Mutation(
        "the coverage unpacks into the workspace again",
        REPORTS_YML, "          name: coverage\n          path: ${{ runner.temp }}/artifacts\n",
        "          name: coverage\n", "W26e", "workflows",
    ),
    Mutation(
        "the coverage arrives before the settings are read",
        REPORTS_YML, "      - name: Take the analysis settings from main\n",
        "      - name: Download early\n        uses: " + REPORTS_DOWNLOAD
        + "\n        with:\n          name: coverage\n          path: ${{ runner.temp }}/artifacts\n\n"
        "      - name: Take the analysis settings from main\n",
        "W26e", "workflows",
    ),
    Mutation(
        "the coverage is never taken in",
        REPORTS_YML, "      - name: Take the coverage report in\n", "      - name: Stage the coverage\n",
        "W26f", "workflows",
    ),
    Mutation(
        "the whole artifact is copied into the workspace",
        REPORTS_YML, 'cp "$STAGED/coverage.xml" "$GITHUB_WORKSPACE/coverage.xml"',
        'cp -R "$STAGED/." "$GITHUB_WORKSPACE/"', "W26g", "workflows",
    ),
    Mutation(
        "a symbolic link in the artifact is taken in",
        REPORTS_YML,
        '          if [ -n "$(find "$STAGED" -type l -print -quit)" ]; then\n'
        '            echo "::error::the artifact carries a symbolic link"\n'
        '            exit 1\n'
        '          fi\n', "", "W26h", "workflows",
    ),
    Mutation(
        "a symbolic link in the checkout is copied through",
        REPORTS_YML,
        '          if [ -n "$(find "$GITHUB_WORKSPACE" -path "$GITHUB_WORKSPACE/.git" -prune -o -type l -print -quit)" ]; then\n'
        '            echo "::error::the checkout carries a symbolic link"\n'
        '            exit 1\n'
        '          fi\n', "", "W26i", "workflows",
    ),
    Mutation(
        "the scanner is not pointed at main's settings",
        REPORTS_YML, 'trusted="-Dproject.settings=$SETTINGS"\n          trusted="$trusted -Dsonar.host.url',
        'trusted="-Dsonar.host.url', "W26", "workflows",
    ),
    Mutation(
        "main's settings are written inside the analysed tree",
        REPORTS_YML, '> "$RUNNER_TEMP/sonar-project.properties"', '> "sonar-project.properties"', "W26c", "workflows",
    ),
    Mutation(
        "a push run's branch reaches the API unchecked",
        REPORTS_YML, "            head=$(printf '%s' \"$HEAD_BRANCH\" | grep -E '^[A-Za-z0-9._/-]+$')\n",
        '            head="$HEAD_BRANCH"\n', "W21e", "workflows", occurrences=2,
    ),
    Mutation(
        "the check job reads the version with the commit's own script",
        RELEASE_YML,
        '          git show "$GITHUB_SHA:.github/scripts/release-version.sh" > .github/scripts/release-version.sh\n',
        "", "R12", "release",
    ),
    Mutation(
        "the check job fetches the version's script from the commit, not from main",
        RELEASE_YML, 'git show "$GITHUB_SHA:.github/scripts/release-version.sh"',
        'git show "$COMMIT:.github/scripts/release-version.sh"', "R12", "release",
    ),
    Mutation(
        "the tag is pushed to whatever host answers first",
        RELEASE_YML, "-o StrictHostKeyChecking=yes", "-o StrictHostKeyChecking=accept-new", "W15j", "workflows",
    ),
    Mutation(
        "a personal token comes back into the release",
        RELEASE_YML, "          GH_TOKEN: ${{ github.token }}\n          RELEASE_DEPLOY_KEY",
        "          GH_TOKEN: ${{ secrets.GHB_PAT_TOKEN }}\n          RELEASE_DEPLOY_KEY", "W15j", "workflows",
    ),
    Mutation(
        "the draft is published before its tag exists",
        RELEASE_YML, "          gh release edit \"$VERSION\" --draft=false\n", "", "W15k", "workflows",
    ),
    Mutation(
        "the release publishes without building the XCFrameworks",
        RELEASE_YML,
        "      - name: Build the XCFrameworks\n        timeout-minutes: 45\n"
        "        run: ./Scripts/build_release_frameworks.sh\n\n",
        "",
        "W15g", "workflows",
    ),
    Mutation(
        "the release builds the XCFrameworks and ships none of them",
        RELEASE_YML, 'assets=("$bundle" build/release/checksums.txt', "assets=(build/release/checksums.txt",
        "W15g", "workflows",
    ),
    Mutation(
        "the release leaves the push credential where the tested code can read it",
        RELEASE_YML, "          persist-credentials: false\n\n      # Main's copy of the script",
        "          persist-credentials: true\n\n      # Main's copy of the script",
        "W15f", "workflows",
    ),
    Mutation(
        "a CI run on any branch counts for the release",
        RELEASE_YML, "head_sha=$COMMIT&branch=$BRANCH&event=push&", "head_sha=$COMMIT&", "W15h", "workflows",
    ),
    Mutation(
        "a version below the newest release passes the ordering check",
        NEWER, 'if [ -n "$newest" ] && [ "$(printf', 'if false && [ "$(printf', "R9d", "release",
    ),
    Mutation(
        "the newest release's own version is refused",
        NEWER, '| sort -V | tail -n 1)" != "$VERSION" ]; then', '| sort -V | tail -n 1)" = "x" ] || true; then',
        "R9c", "release",
    ),
    Mutation(
        "a tag that is not a release is compared",
        NEWER, '{ grep -E "$release" || true; }', "cat", "R9i", "release",
    ),
    Mutation(
        "a failure to list the tags reads as no releases",
        NEWER, "tags=\"$(git for-each-ref --format='%(refname:strip=2)' refs/tags)\"",
        "tags=\"$(git for-each-ref --format='%(refname:strip=2)' refs/tags || true)\"", "R9j", "release",
    ),
    Mutation(
        "the newest release is taken from text order",
        NEWER, '{ grep -E "$release" || true; } | sort -V |', '{ grep -E "$release" || true; } | sort |', "R9n", "release",
    ),
    Mutation(
        "the version is compared as text",
        NEWER, '"$newest" "$VERSION" | sort -V |', '"$newest" "$VERSION" | sort |', "R9e", "release",
    ),
    Mutation(
        "the tags are read through the command a formatting setting changes",
        NEWER, "tags=\"$(git for-each-ref --format='%(refname:strip=2)' refs/tags)\"", 'tags="$(git tag --list)"',
        "R9q", "release",
    ),
    Mutation(
        'the release no longer refuses a version below the newest release',
        RELEASE_YML, '      # A version below the newest release would be published after it. The lines are release-newer.sh\'s,\n      # carried here because the commit checked out may predate that file.\n      - name: Check the version is not below the newest release\n        run: |\n          release=\'^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$\'\n          tags="$(git for-each-ref --format=\'%(refname:strip=2)\' refs/tags)"\n          newest="$(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; } | sort -V | tail -n 1)"\n          if [ -n "$newest" ] && [ "$(printf \'%s\\n%s\\n\' "$newest" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ]; then\n            echo "::error::the newest release is $newest, and $VERSION is lower"\n            exit 1\n          fi\n',
        '', 'W15t', "workflows",
    ),
    Mutation(
        'the check job runs a script the commit it checked out may not have',
        RELEASE_YML, '      # A version below the newest release would be published after it. The lines are release-newer.sh\'s,\n      # carried here because the commit checked out may predate that file.\n      - name: Check the version is not below the newest release\n        run: |\n          release=\'^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$\'\n          tags="$(git for-each-ref --format=\'%(refname:strip=2)\' refs/tags)"\n          newest="$(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; } | sort -V | tail -n 1)"\n          if [ -n "$newest" ] && [ "$(printf \'%s\\n%s\\n\' "$newest" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ]; then\n            echo "::error::the newest release is $newest, and $VERSION is lower"\n            exit 1\n          fi\n',
        '      - name: Check the version is not below the newest release\n        run: .github/scripts/release-newer.sh "$VERSION"\n', 'W15t', "workflows",
    ),
    Mutation(
        'the ordering check is allowed to pass without comparing',
        RELEASE_YML, '      - name: Check the version is not below the newest release\n        run: |\n',
        '      - name: Check the version is not below the newest release\n        run: |\n          exit 0\n', 'W15t', "workflows",
    ),
    Mutation(
        "the check job's comparison drifts from the script's",
        RELEASE_YML, '      # A version below the newest release would be published after it. The lines are release-newer.sh\'s,\n      # carried here because the commit checked out may predate that file.\n      - name: Check the version is not below the newest release\n        run: |\n          release=\'^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$\'\n          tags="$(git for-each-ref --format=\'%(refname:strip=2)\' refs/tags)"\n          newest="$(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; } | sort -V | tail -n 1)"\n          if [ -n "$newest" ] && [ "$(printf \'%s\\n%s\\n\' "$newest" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ]; then\n            echo "::error::the newest release is $newest, and $VERSION is lower"\n            exit 1\n          fi\n',
        '      # A version below the newest release would be published after it. The lines are release-newer.sh\'s,\n      # carried here because the commit checked out may predate that file.\n      - name: Check the version is not below the newest release\n        run: |\n          release=\'^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$\'\n          tags="$(git for-each-ref --format=\'%(refname:strip=2)\' refs/tags)"\n          newest="$(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; } | sort | tail -n 1)"\n          if [ -n "$newest" ] && [ "$(printf \'%s\\n%s\\n\' "$newest" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ]; then\n            echo "::error::the newest release is $newest, and $VERSION is lower"\n            exit 1\n          fi\n', 'W15t', "workflows",
    ),
    Mutation(
        'the job that tags no longer looks for a release cut since the check',
        RELEASE_YML, '          # here. The same lines as release-newer.sh.\n          release=\'^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$\'\n          tags="$(git for-each-ref --format=\'%(refname:strip=2)\' refs/tags)"\n          newest="$(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; } | sort -V | tail -n 1)"\n',
        '          # here. The same lines as release-newer.sh.\n          newest=""\n', 'W15v', "workflows",
    ),
    Mutation(
        'the job that tags finds a lower version and publishes it anyway',
        RELEASE_YML, '            echo "::error::the newest release is $newest, and $VERSION is lower"\n            exit 1\n          fi\n          echo "VERSION=$VERSION" >> "$GITHUB_ENV"\n',
        '            echo "::error::the newest release is $newest, and $VERSION is lower"\n          fi\n          echo "VERSION=$VERSION" >> "$GITHUB_ENV"\n', 'W15v', "workflows",
    ),
    Mutation(
        "the ordering check is switched off by a condition",
        RELEASE_YML, "      - name: Check the version is not below the newest release\n",
        "      - name: Check the version is not below the newest release\n        if: false\n", "W15p", "workflows",
    ),
    Mutation(
        "the release publishes whatever the suite did",
        RELEASE_YML, "    needs: [check, test, build]\n    runs-on: ubuntu-latest\n",
        "    needs: [check, test, build]\n    if: always()\n    runs-on: ubuntu-latest\n", "W15p", "workflows",
    ),
    Mutation(
        "a failed suite is reported as passing to the jobs after it",
        RELEASE_YML, "    name: Test the release\n    needs: check\n",
        "    name: Test the release\n    needs: check\n    continue-on-error: true\n", "W15p", "workflows",
    ),
    Mutation(
        "a re-run of the build cannot replace the files it uploaded",
        RELEASE_YML, "          retention-days: 90\n          overwrite: true\n", "          retention-days: 90\n",
        "W15u", "workflows",
    ),
    Mutation(
        "a tag with a leading zero is read as a release",
        NEWER, "release='^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$'",
        "release='^([0-9]+)\\.([0-9]+)\\.([0-9]+)$'", "R9m", "release",
    ),
    Mutation(
        "the release takes main's head when no commit is named",
        RELEASE_YML, "        required: true\n        type: string\n", "        required: false\n        type: string\n",
        "W15o", "workflows",
    ),
    Mutation(
        "a short SHA is accepted as the commit to release",
        RELEASE_YML, 'if [[ ! "$COMMIT" =~ ^[0-9a-f]{40}$ ]]; then\n            echo "::error::a release names',
        'if [[ ! "$COMMIT" =~ ^[0-9a-f]{7,40}$ ]]; then\n            echo "::error::a release names',
        "W15o", "workflows",
    ),
    Mutation(
        "the publish job takes whatever commit the build reported",
        RELEASE_YML,
        '          if [[ ! "$COMMIT" =~ ^[0-9a-f]{40}$ ]]; then\n            echo "::error::the build reported',
        '          if false; then\n            echo "::error::the build reported',
        "W15o", "workflows",
    ),
    Mutation(
        "a commit that is not on its version's branch is released",
        RELEASE_YML, 'if [ -z "$branch" ]; then', "if false; then", "R10d", "release",
    ),
    Mutation(
        "the publish job checks out the commit without the tags or history its checks read",
        RELEASE_YML, "          ref: ${{ needs.check.outputs.commit }}\n          fetch-depth: 0\n",
        "          ref: ${{ needs.check.outputs.commit }}\n", "W15q", "workflows",
    ),
    Mutation(
        "the build job checks out the commit without main to compare it to",
        RELEASE_YML, "          ref: ${{ inputs.commit }}\n          fetch-depth: 0\n",
        "          ref: ${{ inputs.commit }}\n", "W15q", "workflows",
    ),
    Mutation(
        "the publish job checks out main's head instead of the named commit",
        RELEASE_YML, "          ref: ${{ needs.check.outputs.commit }}\n          fetch-depth: 0\n",
        "          fetch-depth: 0\n", "W15q", "workflows",
    ),
    Mutation(
        "the approver is not shown which commit the approval releases",
        RELEASE_YML, '            echo "> $(git log -1 --format=%s "$COMMIT")"\n', "", "W15r", "workflows",
    ),
    Mutation(
        "the approver is shown the subject line and not the commit",
        RELEASE_YML, '            echo "Releasing \\`$VERSION\\` from \\`$COMMIT\\`:"\n', "", "W15r", "workflows",
    ),
    Mutation(
        "an optional release-notes input is accepted",
        RELEASE_YML,
        '      release_notes:\n        description: "Release notes (markdown), published as the release body"\n'
        '        required: true\n',
        '      release_notes:\n        description: "Release notes (markdown), published as the release body"\n'
        '        required: false\n',
        "W15w", "workflows",
    ),
    Mutation(
        "an empty release-notes input publishes an empty release",
        RELEASE_YML,
        '          if [ -z "${RELEASE_NOTES//[[:space:]]/}" ]; then\n'
        '            echo "::error::release_notes is blank, and a release is published with notes written for it"\n'
        '            exit 1\n          fi\n',
        '          if [ -z "${RELEASE_NOTES//[[:space:]]/}" ]; then\n'
        '            echo "::error::release_notes is blank, and a release is published with notes written for it"\n'
        '          fi\n',
        "W15w", "workflows",
    ),
    Mutation(
        "a whitespace-only release-notes input publishes a blank release",
        RELEASE_YML,
        '          if [ -z "${RELEASE_NOTES//[[:space:]]/}" ]; then\n',
        '          if [ -z "$RELEASE_NOTES" ]; then\n',
        "W15w", "workflows",
    ),
    Mutation(
        "the release notes carry the commit subjects",
        RELEASE_YML,
        '          printf \'%s\\n\' "$RELEASE_NOTES" > release-notes.md\n',
        '          printf \'%s\\n\' "$RELEASE_NOTES" > release-notes.md\n'
        '            git log -n 50 --pretty=format:"- %s" >> release-notes.md\n',
        "W15w", "workflows",
    ),
    Mutation(
        "a resumed draft publishes the notes it was created with",
        RELEASE_YML,
        '              # The draft carries the notes this run wrote, whichever attempt created it.\n'
        '              gh release edit "$VERSION" --notes-file release-notes.md\n'
        '              gh release upload "$VERSION" --clobber "${assets[@]}"\n',
        '              gh release upload "$VERSION" --clobber "${assets[@]}"\n',
        "W15w", "workflows",
    ),
    Mutation(
        "the release notes are bound to a literal the workflow writes",
        RELEASE_YML,
        "\n      RELEASE_NOTES: ${{ inputs.release_notes }}\n",
        "\n      RELEASE_NOTES: placeholder notes\n",
        "W15w", "workflows",
    ),
    Mutation(
        "the check job judges a literal rather than the notes the release publishes",
        RELEASE_YML,
        "\n          RELEASE_NOTES: ${{ inputs.release_notes }}\n",
        "\n          RELEASE_NOTES: placeholder notes\n",
        "W15w", "workflows",
    ),
    Mutation(
        "blank release notes are refused only after the approval",
        RELEASE_YML,
        "      - name: Check the release notes are written\n",
        "      - name: Check the notes\n",
        "R13b", "workflows",
    ),
    Mutation(
        "one step queries CI for main's head through its own environment",
        RELEASE_YML, "      - name: Require a passing CI run on the branch for this commit\n        env:\n",
        "      - name: Require a passing CI run on the branch for this commit\n        env:\n          COMMIT: ${{ github.sha }}\n",
        "W15q", "workflows",
    ),
    Mutation(
        "the suite tests main's head after checking out the named commit",
        RELEASE_YML, "      - uses: $/.github/actions/ios-toolchain\n        with:\n          xcode: default\n\n      - name: Install xcpretty\n",
        "      - name: Move to main\n        run: git checkout -q origin/main\n\n"
        "      - uses: $/.github/actions/ios-toolchain\n        with:\n          xcode: default\n\n      - name: Install xcpretty\n",
        "W15q", "workflows",
    ),
    Mutation(
        "a commit that is not on its version's branch only warns",
        RELEASE_YML, "      - name: Check the commit is on its release or hotfix branch\n",
        "      - name: Check the commit is on its release or hotfix branch\n        continue-on-error: true\n",
        "W15p", "workflows",
    ),
    Mutation(
        "a command hides behind an echo and acts on main's head",
        RELEASE_YML, '            echo "::error::tag $VERSION already names $tagged, not $COMMIT"\n            exit 1\n          fi\n\n      # A version below',
        '            echo "::error::tag $VERSION already names $tagged, not $COMMIT"\n            exit 1\n          fi\n'
        '          echo ok; git rev-parse "$GITHUB_SHA"\n\n      # A version below',
        "W15s", "workflows",
    ),
    Mutation(
        "the tag names main's head through an expression",
        RELEASE_YML, "      COMMIT: ${{ needs.check.outputs.commit }}\n", "      COMMIT: ${{ github.sha }}\n",
        "W15s", "workflows",
    ),
    Mutation(
        "the XCFrameworks wait for the suite, so a re-run of the suite rebuilds them",
        RELEASE_YML, "    name: Build the release\n    needs: check\n", "    name: Build the release\n    needs: [check, test]\n",
        "W15u", "workflows",
    ),
    Mutation(
        "the built files expire before a re-run of the suite can publish them",
        RELEASE_YML, "          retention-days: 90\n", "          retention-days: 1\n", "W15u", "workflows",
    ),
    Mutation(
        "the suite job builds the XCFrameworks as well",
        RELEASE_YML, "            | xcpretty && exit ${PIPESTATUS[0]}\n\n",
        "            | xcpretty && exit ${PIPESTATUS[0]}\n\n      - name: Build here too\n"
        "        run: ./Scripts/build_release_frameworks.sh\n\n", "W15u", "workflows",
    ),
    Mutation(
        "the release publishes without waiting for the suite",
        RELEASE_YML, "    needs: [check, test, build]\n", "    needs: [check, build]\n", "W15l", "workflows",
    ),
    Mutation(
        "the suite job checks out main's head",
        RELEASE_YML, "    name: Test the release\n    needs: check\n    # The same image as the build job, so the release is tested on the Xcode it\n"
        "    # builds its XCFrameworks with.\n    runs-on: xcode-27\n    permissions:\n"
        "      contents: read\n\n    steps:\n      - name: Checkout\n        uses: " + RELEASE_CHECKOUT + "\n"
        "        with:\n          ref: ${{ needs.check.outputs.commit }}\n",
        "    name: Test the release\n    needs: check\n    # The same image as the build job, so the release is tested on the Xcode it\n"
        "    # builds its XCFrameworks with.\n    runs-on: xcode-27\n    permissions:\n"
        "      contents: read\n\n    steps:\n      - name: Checkout\n        uses: " + RELEASE_CHECKOUT + "\n"
        "        with:\n", "W15q", "workflows",
    ),
    Mutation(
        "the suite job can write to the repository",
        RELEASE_YML, "    name: Test the release\n    needs: check\n    # The same image as the build job, so the release is tested on the Xcode it\n"
        "    # builds its XCFrameworks with.\n    runs-on: xcode-27\n    permissions:\n      contents: read\n",
        "    name: Test the release\n    needs: check\n    # The same image as the build job, so the release is tested on the Xcode it\n"
        "    # builds its XCFrameworks with.\n    runs-on: xcode-27\n    permissions:\n      contents: write\n",
        "W15i", "workflows",
    ),
    Mutation(
        "the release's tag falls back to the default branch's head",
        RELEASE_YML, 'gh release create "$VERSION" --draft --target "$COMMIT"',
        'gh release create "$VERSION" --draft', "W15c", "workflows",
    ),
    Mutation(
        "the harness stops running on the file the gate reads",
        SCRIPTS_YML,
        "      # The release gate reads the version this file declares.\n"
        "      - 'Sources/PayabliSDKCore/PayabliSDKCore.swift'\n",
        "",
        "W11", "workflows",
    ),
    Mutation(
        "the shared list is emptied",
        HARDWARE_LIST,
        "PayabliSDKTapToPayTests/SecureStorageTests/testKeychainRoundTripIfAvailable\n"
        "PayabliSDKTapToPayTests/SecureStorageTests/testKeychainItemsAreWrittenForThisDeviceOnlyIfAvailable\n"
        "PayabliSDKTapToPayTests/SecureStorageTests/testRewritingALegacyItemStopsItTravellingIfAvailable\n"
        "PayabliSDKTapToPayTests/SecureStorageTests/testTheSweepRewritesAStoredItemAndKeepsItsValueIfAvailable\n"
        "PayabliSDKTapToPayTests/SecureStorageTests/testTheSweepStoresNothingForAKeyThatHasNoItemIfAvailable\n",
        "",
        "W12d", "workflows",
    ),
    # Release and hotfix branches.
    Mutation(
        "a commit on its hotfix branch is refused",
        RELEASE_YML, 'for candidate in "release/$VERSION" "hotfix/$VERSION"; do',
        'for candidate in "release/$VERSION"; do', "R10b", "release",
    ),
    Mutation(
        "the release branch is named by a literal rather than the declared version",
        RELEASE_YML, 'for candidate in "release/$VERSION" "hotfix/$VERSION"; do',
        'for candidate in "release/0.2.0" "hotfix/$VERSION"; do', "R10f", "release",
    ),
    Mutation(
        "the commit is looked for in the checkout's own history rather than on the branch",
        RELEASE_YML, 'git merge-base --is-ancestor "$COMMIT" "refs/remotes/origin/$candidate"; then',
        'git merge-base --is-ancestor "$COMMIT" HEAD; then', "R10", "release",
    ),
    Mutation(
        "the branch step reports main whatever it found",
        RELEASE_YML, 'echo "branch=$branch" >> "$GITHUB_OUTPUT"', 'echo "branch=main" >> "$GITHUB_OUTPUT"',
        "R10", "release",
    ),
    Mutation(
        "the CI query goes back to main",
        RELEASE_YML, "head_sha=$COMMIT&branch=$BRANCH&event=push&", "head_sha=$COMMIT&branch=main&event=push&",
        "W15h", "workflows",
    ),
    Mutation(
        "the CI query names a branch of its own rather than the one the commit was found on",
        RELEASE_YML, "          BRANCH: ${{ steps.branch.outputs.branch }}\n", "          BRANCH: main\n",
        "W15h", "workflows",
    ),
    Mutation(
        "an earlier release is looked for in its own tag rather than in main",
        RELEASE_YML, 'if ! git merge-base --is-ancestor "refs/tags/$tag^{commit}" refs/remotes/origin/main; then',
        'if ! git merge-base --is-ancestor "refs/tags/$tag^{commit}" "refs/tags/$tag"; then', "R11c", "release", occurrences=2,
    ),
    Mutation(
        "main is named short in the merge-back check, so a tag of that name stands in for it",
        RELEASE_YML, '"refs/tags/$tag^{commit}" refs/remotes/origin/main; then', '"refs/tags/$tag^{commit}" origin/main; then',
        "R11h", "release", occurrences=2,
    ),
    Mutation(
        "every tag counts as a release in the merge-back check",
        RELEASE_YML, 'for tag in $(printf \'%s\\n\' "$tags" | { grep -E "$release" || true; }); do',
        'for tag in $(printf \'%s\\n\' "$tags"); do', "R11e", "release", occurrences=2,
    ),
    Mutation(
        "the merge-back check looks at later releases instead of earlier ones",
        RELEASE_YML, '| sort -V | head -n 1)" = "$tag" ]', '| sort -V | tail -n 1)" = "$tag" ]', "R11c", "release", occurrences=2,
    ),
    Mutation(
        "a resumed release is refused for its own tag",
        RELEASE_YML, 'if [ "$tag" != "$VERSION" ] && [', "if [", "R11f", "release", occurrences=2,
    ),
    Mutation(
        "a release missing from main only warns",
        RELEASE_YML, "      - name: Check every earlier release is in main and in the commit\n",
        "      - name: Check every earlier release is in main and in the commit\n        continue-on-error: true\n",
        "W15p", "workflows",
    ),
    Mutation(
        "a commit that lacks an earlier release is cut",
        RELEASE_YML, 'if ! git merge-base --is-ancestor "refs/tags/$tag^{commit}" "$COMMIT"; then', "if false; then",
        "R11i", "release", occurrences=2,
    ),
    Mutation(
        "the earlier release is looked for in main's head rather than in the commit cut",
        RELEASE_YML, 'if ! git merge-base --is-ancestor "refs/tags/$tag^{commit}" "$COMMIT"; then',
        'if ! git merge-base --is-ancestor "refs/tags/$tag^{commit}" refs/remotes/origin/main; then', "R11i", "release", occurrences=2,
    ),
    Mutation(
        "the job that tags stops checking every earlier release",
        RELEASE_YML, "      - name: Check again that every earlier release is in main and in the commit\n        run: |\n",
        "      - name: Check again that every earlier release is in main and in the commit\n        run: |\n          exit 0\n",
        "W15x", "workflows",
    ),
    Mutation(
        "a fork's pull request into main passes on its branch name",
        SOURCE_YML, 'if [ "$HEAD_REPO" != "$GITHUB_REPOSITORY" ]; then', "if false; then", "W19k", "workflows",
    ),
    Mutation(
        "the source-branch check runs the pull request's own copy of itself",
        SOURCE_YML, "on:\n  pull_request_target:\n", "on:\n  pull_request:\n", "W19", "workflows",
    ),
    Mutation(
        "the source-branch check checks out the pull request it runs main's copy for",
        SOURCE_YML, "    steps:\n", "    steps:\n      - uses: actions/checkout@v4\n", "W19", "workflows",
    ),
    Mutation(
        "a push run the release reads can be cancelled by the next merge",
        CI_YML, "cancel-in-progress: ${{ github.event_name == 'pull_request' }}", "cancel-in-progress: true",
        "W18b", "workflows",
    ),
    Mutation(
        "push runs share a group, so a newer push cancels one still waiting",
        CI_YML, "group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}",
        "group: ci-${{ github.ref }}", "W18b", "workflows",
    ),
    Mutation(
        "push runs are grouped by commit, so a push of the same commit to a new branch replaces one waiting",
        CI_YML, "group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}",
        "group: ci-${{ github.event_name == 'pull_request' && github.ref || github.sha }}", "W18b", "workflows",
    ),
    Mutation(
        "the change report checks out the merge into the base again",
        CI_YML, "          ref: ${{ github.event.pull_request.head.sha }}\n          fetch-depth: 0\n",
        "          fetch-depth: 0\n", "W18d", "workflows",
    ),
    Mutation(
        "every CI job builds the merge, while the analysis reads the head",
        CI_YML, "          ref: ${{ github.event.pull_request.head.sha }}\n",
        "          ref: ${{ github.ref }}\n", "W18d", "workflows", occurrences=4,
    ),
    Mutation(
        "a push to a hotfix branch runs no CI",
        CI_YML, "  push:\n    branches: [main, 'release/**', 'hotfix/**']\n", "  push:\n    branches: [main, 'release/**']\n",
        "W18", "workflows",
    ),
    Mutation(
        "a pull request into a release branch gets no interface check",
        INTERFACE_YML, "branches: [main, 'release/**', 'hotfix/**']", "branches: [main, 'hotfix/**']",
        "W18c", "workflows",
    ),
    Mutation(
        "the source-branch check passes every branch",
        SOURCE_YML, "              exit 1\n", "              exit 0\n", "W19f", "workflows",
    ),
    Mutation(
        "a Dependabot pull request into main is refused",
        SOURCE_YML, "release/?*|hotfix/?*|dependabot/?*|ci/?*) ;;", "release/?*|hotfix/?*|ci/?*) ;;", "W19e", "workflows",
    ),
    Mutation(
        "a bare release/ prefix passes the source-branch check",
        SOURCE_YML, "release/?*|hotfix/?*|dependabot/?*|ci/?*) ;;", "release/*|hotfix/?*|dependabot/?*|ci/?*) ;;",
        "W19h", "workflows",
    ),
    Mutation(
        "a ci pull request into main is refused",
        SOURCE_YML, "release/?*|hotfix/?*|dependabot/?*|ci/?*) ;;", "release/?*|hotfix/?*|dependabot/?*) ;;",
        "W19l", "workflows",
    ),
    Mutation(
        "a bare ci/ prefix passes the source-branch check",
        SOURCE_YML, "release/?*|hotfix/?*|dependabot/?*|ci/?*) ;;", "release/?*|hotfix/?*|dependabot/?*|ci/*) ;;",
        "W19m", "workflows",
    ),
    Mutation(
        "a ci/ prefix is matched anywhere in the branch name",
        SOURCE_YML, "release/?*|hotfix/?*|dependabot/?*|ci/?*) ;;", "release/?*|hotfix/?*|dependabot/?*|*ci/?*) ;;",
        "W19n", "workflows",
    ),
    Mutation(
        "the head branch is interpolated into the script",
        SOURCE_YML, 'case "$HEAD_REF" in', 'case "${{ github.head_ref }}" in', "W19b", "workflows",
    ),
    Mutation(
        "a pull request retargeted to main is not checked",
        SOURCE_YML, "types: [opened, synchronize, reopened, edited]", "types: [opened, synchronize, reopened]",
        "W19", "workflows",
    ),
    Mutation(
        "the source-branch check holds the default token",
        SOURCE_YML, "permissions: {}\n", "", "W19", "workflows",
    ),
    Mutation(
        "the harness does not run on a pull request changing the source-branch check",
        SCRIPTS_YML,
        "      - '.github/workflows/source-branch.yml'\n      - '.github/workflows/pr-reports.yml'\n"
        "      - '.github/hardware-only-tests.txt'\n      # The",
        "      - '.github/workflows/pr-reports.yml'\n      - '.github/hardware-only-tests.txt'\n      # The",
        "W11", "workflows",
    ),
    Mutation(
        "the harness does not run on a pull request changing the reporting workflow",
        SCRIPTS_YML,
        "      - '.github/workflows/pr-reports.yml'\n      - '.github/hardware-only-tests.txt'\n      # The",
        "      - '.github/hardware-only-tests.txt'\n      # The", "W11", "workflows",
    ),
    Mutation(
        "the harness does not run on a pull request changing the Dependabot config",
        SCRIPTS_YML,
        "      - '.github/workflows/**'\n      - '.github/dependabot.yml'\n",
        "      - '.github/workflows/**'\n", "W11", "workflows",
    ),
]


def stage(scratch: Path) -> None:
    # The helper is copied but never mutated: the workflows invoke it, so a scratch tree without it would
    # fail for a reason unrelated to the mutation under test.
    for relative in (*COPIED, ".github/scripts/hardware-only-skips.sh"):
        target = scratch / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(REPO_ROOT / relative, target)


def run_verify(scratch: Path, half: str) -> tuple[int, str]:
    result = subprocess.run(
        [sys.executable, str(scratch / ".github" / "scripts" / "tests" / "verify.py")],
        capture_output=True, text=True, timeout=600, check=False,
        env={**dict(__import__("os").environ), "NIGHTLY_ONLY": half},
    )
    return result.returncode, result.stdout + result.stderr


def failed_labels(output: str) -> list[str]:
    return [
        line.strip()[len("FAIL "):].strip()
        for line in output.splitlines()
        if line.strip().startswith("FAIL ")
    ]


def parses(path: Path) -> bool:
    """Whether the mutated file still loads, checked by whatever can actually read that kind of file.

    Per suffix, rather than Python-or-YAML. Treating everything else as YAML rejected a shell script that
    was perfectly valid and reported three sound mutations as INVALID, which reads as a stale anchor and
    sends the next reader to re-point one that was already right. A plain list has no parser and needs
    none.
    """
    text = path.read_text(encoding="utf-8")
    if path.suffix == ".py":
        try:
            ast.parse(text)
        except SyntaxError:
            return False
        return True
    if path.suffix == ".sh":
        result = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True,
                                timeout=30, check=False)
        return result.returncode == 0
    if path.suffix not in (".yml", ".yaml"):
        return True
    try:
        import yaml
    except ImportError:
        # No parser, so this safeguard cannot run. Say so rather than passing silently.
        print("  note: PyYAML is absent, so mutated workflows are not parse-checked")
        return True
    try:
        yaml.safe_load(text)
    except yaml.YAMLError:
        return False
    return True


def main() -> int:
    ok = 0
    bad: list[tuple[str, str]] = []

    with tempfile.TemporaryDirectory() as tmp:
        baseline = Path(tmp) / "baseline"
        stage(baseline)
        # Every half a mutation can name, taken from the mutations themselves rather than listed here.
        # The helper half was added and this list was not, so a pre-existing helper failure could have
        # been credited to a helper mutation, which is the one thing the baseline exists to rule out.
        halves = sorted({mutation.half for mutation in MUTATIONS})
        for half in halves:
            code, output = run_verify(baseline, half)
            if code != 0:
                print(f"INVALID: the unmutated copy is already failing the {half} half")
                print(output[-2000:])
                return 2
        print(f"baseline green for {', '.join(halves)} ({len(MUTATIONS)} mutations to apply)\n")

        for mutation in MUTATIONS:
            scratch = Path(tmp) / "scratch"
            if scratch.exists():
                shutil.rmtree(scratch)
            stage(scratch)
            target = scratch / mutation.path

            text = target.read_text(encoding="utf-8")
            occurrences = text.count(mutation.anchor)
            if occurrences != mutation.occurrences:
                bad.append((mutation.name, f"anchor matched {occurrences} times in {mutation.path}"))
                print(f"  INVALID {mutation.name}")
                continue

            target.write_text(text.replace(mutation.anchor, mutation.replacement), encoding="utf-8")
            if not parses(target):
                bad.append((mutation.name, f"the mutated {mutation.path} no longer parses"))
                print(f"  INVALID {mutation.name}")
                continue

            code, output = run_verify(scratch, mutation.half)
            labels = failed_labels(output)
            hit = [label for label in labels if label.split()[0] == mutation.expect]
            if code != 0 and hit:
                ok += 1
                print(f"  caught  {mutation.name}\n            by {hit[0][:90]}")
            elif code != 0:
                bad.append((
                    mutation.name,
                    f"turned the run red, but {mutation.expect} passed. Failed instead: "
                    f"{'; '.join(labels)[:200]}",
                ))
                print(f"  MISSED  {mutation.name}")
            else:
                bad.append((mutation.name, f"{mutation.expect} did not notice; nothing failed"))
                print(f"  MISSED  {mutation.name}")

    print()
    for name, why in bad:
        print(f"  FAILED {name}\n           {why}")

    if not ok and not bad:
        print("  FAILED: no mutations ran at all")
        return 1

    print(f"\n{ok} caught, {len(bad)} not caught")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

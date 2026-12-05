#!/usr/bin/env bash
#
# Fails when a Release build of the core module still carries a session seam the SDK's own tests use.
#
#   .github/scripts/release-test-seams.sh <Release-iphoneos products directory>
#
# The tests run in Debug, so a seam compiled into Release passes every test and shows only in the Release
# object. The optimizer removes a seam no Release code calls, which then does not ship and is not reported.

set -euo pipefail

if [ "$#" -ne 1 ]; then
    echo "usage: $0 <Release products directory>" >&2
    exit 2
fi

object="$1/PayabliSDKCore.o"
if [ ! -s "$object" ]; then
    echo "error: no Release core object at $object" >&2
    exit 1
fi

# A failure of `nm` or the demangler fails the script, so an unreadable object is never reported clean.
symbols="$(nm "$object" | xcrun swift-demangle)"
# The core object names the session in dozens of symbols; fewer than ten means it is not that object.
session_symbols="$(printf '%s\n' "$symbols" | awk '/PayabliSDKCore\.PayabliSession/ { n++ } END { print n + 0 }')"
if [ "$session_symbols" -lt 10 ]; then
    echo "error: $object names almost no session symbols, so it cannot show what ships" >&2
    exit 1
fi

seams='resetForTesting|testTelemetryTransport|PayabliSession\.[^ ]*\((config: [^)]*)?(urlSession|deviceIdentity|telemetryTransport|makeSession):'
# grep exits 1 for no match and 2 for an error, and only the first is clean.
status=0
found="$(printf '%s\n' "$symbols" | grep -oE "$seams")" || status=$?
if [ "$status" -eq 0 ]; then
    echo "error: the Release core module carries test seams:" >&2
    printf '%s\n' "$found" | sort -u >&2
    exit 1
elif [ "$status" -ne 1 ]; then
    echo "error: the seam search failed (grep exit $status)" >&2
    exit 1
fi

# A wiring that can hold a test's value stores its members, and each stored member keeps a field record after the
# optimizer removes every accessor. The session stores a device identity, so an object without that record carries
# no field records to read.
fields="$(strings -a "$object")"
if ! grep -qx 'deviceIdentity' <<<"$fields"; then
    echo "error: $object carries no field records, so a stored wiring member cannot be seen" >&2
    exit 1
fi
stored_status=0
stored="$(grep -xE 'urlSession|telemetryTransport|makeSession' <<<"$fields")" || stored_status=$?
if [ "$stored_status" -eq 0 ]; then
    echo "error: the Release core module stores test replacements:" >&2
    printf '%s\n' "$stored" | sort -u >&2
    exit 1
elif [ "$stored_status" -ne 1 ]; then
    echo "error: the field record search failed (grep exit $stored_status)" >&2
    exit 1
fi

echo "no test seam in $object"

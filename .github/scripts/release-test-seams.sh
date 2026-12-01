#!/usr/bin/env bash
#
# Fails when a Release build of the core module still carries a session seam the SDK's own tests use.
#
#   .github/scripts/release-test-seams.sh <Release-iphoneos products directory>
#
# The seams are compiled only in a debug build, so a change that moves one out of that condition still
# compiles and passes every test, which run in Debug. Only the Release object shows it.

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

# `nm` and the demangler fail into the pipeline's status rather than leaving an empty list that reads as clean.
symbols="$(nm "$object" | xcrun swift-demangle)"
# A real core module has thousands of symbols; a handful means the wrong file or a stripped one.
if [ "$(printf '%s\n' "$symbols" | grep -c 'PayabliSDKCore.PayabliSession')" -lt 10 ]; then
    echo "error: $object names almost no session symbols, so it cannot show what ships" >&2
    exit 1
fi

seams='resetForTesting|testTelemetryTransport|PayabliSession\.[^ ]*\((config: [^)]*)?(urlSession|deviceIdentity|telemetryTransport|makeSession):'
if found="$(printf '%s\n' "$symbols" | grep -E "$seams")"; then
    echo "error: the Release core module carries test seams:" >&2
    printf '%s\n' "$found" | grep -oE "$seams" | sort -u >&2
    exit 1
fi

echo "no test seam in $object"

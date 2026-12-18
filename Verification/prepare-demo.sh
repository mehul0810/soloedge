#!/bin/bash
# Prints a freshly generated private temporary workspace. Never launches the app.
set -euo pipefail
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/soloedge-demo-build.XXXXXX")
xcrun swiftc -package-name SoloLedgerPrototype -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
    Sources/LedgerCore/*.swift Verification/DemoLedger.swift -o "$build/DemoLedger"
"$build/DemoLedger" "$@"

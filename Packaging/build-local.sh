#!/bin/bash
# Local Apple Silicon development artifact only. No identity lookup, installation or upload.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022
mkdir -p .build
out=$(mktemp -d "$PWD/.build/SoloEdge-local.XXXXXX")
app="$out/SoloEdge.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/SoloEdge.iconset"
plutil -lint Packaging/Info.plist
cp Packaging/Info.plist "$app/Contents/Info.plist"
xcrun swiftc -swift-version 6 -warnings-as-errors Packaging/DrawIcon.swift -o "$out/DrawIcon"
"$out/DrawIcon" "$out/SoloEdge.iconset"
iconutil -c icns "$out/SoloEdge.iconset" -o "$app/Contents/Resources/SoloEdge.icns"
swift build -c release --arch arm64 --product SoloEdge -Xswiftc -warnings-as-errors
bin=$(swift build -c release --arch arm64 --show-bin-path)
cp "$bin/SoloEdge" "$app/Contents/MacOS/SoloEdge"
codesign --sign - --options runtime --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$out/SoloEdge-local.zip"
ditto -x -k "$out/SoloEdge-local.zip" "$out/check"
codesign --verify --deep --strict "$out/check/SoloEdge.app"
cmp "$app/Contents/MacOS/SoloEdge" "$out/check/SoloEdge.app/Contents/MacOS/SoloEdge"
shasum -a 256 "$out/SoloEdge-local.zip"
echo "$app"

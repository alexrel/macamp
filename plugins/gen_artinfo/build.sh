#!/bin/bash
# Builds the General Purpose Art Info plug-in: build/MacAmp-Art-Info-1.0.zip.
set -euo pipefail

VERSION="1.0"
MIN_MACOS="14.0"
TOOL="gen_artinfo"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-artinfo.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Art Info.macampplugin"
ZIP="$ROOT/build/MacAmp-Art-Info-$VERSION.zip"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -parse-as-library -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -parse-as-library -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # the three services' answers read, lines wrapped

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cat > "$PLUGIN/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.artinfo</string>
    <key>CFBundleName</key><string>MacAmp Art Info</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleExecutable</key><string>$TOOL</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Art Info $VERSION [gen_artinfo]</string>
    <key>MacAmpPluginAPI</key><integer>1</integer>
    <key>MacAmpPluginNetwork</key><true/>
    <key>MacAmpPluginRequires</key>
    <array>
        <string>playlist.read</string>
        <string>window.controls</string>
        <string>window.picture</string>
    </array>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$PLUGIN"

"$PLUGIN_CHECK" "$PLUGIN" --script "$DIR/check.jsonl"

rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"

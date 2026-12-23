#!/bin/bash
# Builds the General Purpose Track Notebook plug-in: build/MacAmp-Track-Notebook-1.0.zip.
set -euo pipefail

VERSION="1.0"
MIN_MACOS="14.0"
TOOL="gen_notebook"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-notebook.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Track Notebook.macampplugin"
ZIP="$ROOT/build/MacAmp-Track-Notebook-$VERSION.zip"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -parse-as-library -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -parse-as-library -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # notes made, saved and read back

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cat > "$PLUGIN/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.notebook</string>
    <key>CFBundleName</key><string>MacAmp Track Notebook</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleExecutable</key><string>$TOOL</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Track Notebook $VERSION [gen_notebook]</string>
    <key>MacAmpPluginAPI</key><integer>1</integer>
    <key>MacAmpPluginNetwork</key><false/>
    <key>MacAmpPluginRequires</key>
    <array>
        <string>menu.items</string>
        <string>window.controls</string>
        <string>settings.button</string>
    </array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>find</string>
            <key>title</key><string>Find songs on</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Apple Music</string>
            <key>choices</key>
            <array><string>Apple Music</string><string>YouTube</string></array>
        </dict>
        <dict>
            <key>key</key><string>exportFolder</string>
            <key>title</key><string>Export to folder</string>
            <key>type</key><string>text</string>
            <key>default</key><string>~/Music</string>
        </dict>
        <dict>
            <key>key</key><string>export</string>
            <key>title</key><string>Export notes (CSV)</string>
            <key>type</key><string>button</string>
        </dict>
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

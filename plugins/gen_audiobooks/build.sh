#!/bin/bash
# Builds the General Purpose Audiobooks plug-in: build/MacAmp-Audiobooks-1.0.zip.
set -euo pipefail

VERSION="1.0"
MIN_MACOS="14.0"
TOOL="gen_audiobooks"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-audiobooks.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Audiobooks.macampplugin"
ZIP="$ROOT/build/MacAmp-Audiobooks-$VERSION.zip"
SDK="$(xcrun --show-sdk-path)"
SOURCES=("$DIR/$TOOL.swift" "$DIR/$TOOL+Library.swift" "$DIR/$TOOL+Store.swift" "$DIR/$TOOL+Window.swift" "$DIR/$TOOL+SelfTest.swift"
         "$ROOT/MacAmp/Core/TextEncoding.swift") # the player's repair of Russian tags
BUILDS=()
trap 'rm -rf "$WORK"' EXIT

for arch in arm64 x86_64; do
    xcrun swiftc -O -parse-as-library -target "$arch-apple-macos$MIN_MACOS" -sdk "$SDK" "${SOURCES[@]}" -o "$WORK/$TOOL-$arch" &
    BUILDS+=($!)
done
for build in "${BUILDS[@]}"; do wait "$build"; done
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # folders read, places, speed, jumps, history, reading time, every page of the window

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cat > "$PLUGIN/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.audiobooks</string>
    <key>CFBundleName</key><string>MacAmp Audiobooks</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleExecutable</key><string>$TOOL</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Audiobooks $VERSION [gen_audiobooks]</string>
    <key>MacAmpPluginAPI</key><integer>1</integer>
    <key>MacAmpPluginNetwork</key><false/>
    <key>MacAmpPluginRequires</key>
    <array>
        <string>playlist.read</string>
        <string>player.speed</string>
        <string>window.rows</string>
        <string>enqueue.files</string>
        <string>settings.button</string>
    </array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>folder</string>
            <key>title</key><string>Books folder</string>
            <key>type</key><string>text</string>
            <key>default</key><string>~/Audiobooks</string>
        </dict>
        <dict>
            <key>key</key><string>rescan</string>
            <key>title</key><string>Look for new books</string>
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

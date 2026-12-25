#!/bin/bash
# Builds the DSP/Effect Enhancer 0.17 Remake: build/MacAmp-Enhancer-017-Remake-1.0.zip.
set -euo pipefail

VERSION="1.0"
MIN_MACOS="14.0"
TOOL="dsp_enhancer017"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-dsp-enhancer017.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Enhancer 0.17 Remake.macampplugin"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # a ring as MacAmp makes it, one pass

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
# Its own window (window.skin): the original's look redrawn as vectors by
# skin/build_skin.py, and the labelled thumbs the plug-in moves over MacAmp's invisible ones
mkdir -p "$PLUGIN/Contents/Resources"
cp "$DIR/skin/skin.json" "$DIR/skin/skin.png" "$DIR/skin/skin@2x.png" "$DIR/skin/skin@4x.png" "$PLUGIN/Contents/Resources/"
cp -R "$DIR/skin/thumbs" "$PLUGIN/Contents/Resources/thumbs"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cat > "$PLUGIN/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.enhancer017</string>
    <key>CFBundleName</key><string>MacAmp Enhancer 0.17 Remake</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>MacAmpPluginKind</key><string>dsp</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>Enhancer 0.17 Remake $VERSION, after Adrian Iosif [dsp_enhancer017]</string>
    <key>MacAmpPluginAPI</key><integer>1</integer>
    <key>MacAmpPluginNetwork</key><false/>
    <key>MacAmpPluginRequires</key>
    <array><string>audio.process</string><string>settings.number</string><string>window.skin.layout</string><string>window.lines</string><string>window.skin.parts</string></array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>power</string>
            <key>title</key><string>Power</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><true/>
        </dict>
        <dict>
            <key>key</key><string>volume</string>
            <key>title</key><string>Volume</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>72</integer>
        </dict>
        <dict>
            <key>key</key><string>harmonicBass</string>
            <key>title</key><string>Harmonic Bass</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>31</integer>
        </dict>
        <dict>
            <key>key</key><string>harmonicBassRange</string>
            <key>title</key><string>Harmonic Bass Range</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>50</integer>
        </dict>
        <dict>
            <key>key</key><string>drumBass</string>
            <key>title</key><string>Drum Bass</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>30</integer>
        </dict>
        <dict>
            <key>key</key><string>drumBassRange</string>
            <key>title</key><string>Drum Bass Range</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>50</integer>
        </dict>
        <dict>
            <key>key</key><string>drySignal</string>
            <key>title</key><string>Dry Signal</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>100</integer>
        </dict>
        <dict>
            <key>key</key><string>harmonicTreble</string>
            <key>title</key><string>Harmonic Treble</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>50</integer>
        </dict>
        <dict>
            <key>key</key><string>harmonicTrebleRange</string>
            <key>title</key><string>Harmonic Treble Range</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>50</integer>
        </dict>
        <dict>
            <key>key</key><string>ambience</string>
            <key>title</key><string>Ambience</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>0</integer>
        </dict>
        <dict>
            <key>key</key><string>ambienceRange</string>
            <key>title</key><string>Ambience Range</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>50</integer>
        </dict>
        <dict>
            <key>key</key><string>boost</string>
            <key>title</key><string>Boost</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><false/>
        </dict>
    </array>
</dict>
</plist>
EOF
codesign --force --deep --sign - "$PLUGIN"

"$PLUGIN_CHECK" "$PLUGIN" --script "$DIR/check.jsonl" --fixtures "$ROOT/scripts/fixtures"

ZIP="$ROOT/build/MacAmp-Enhancer-017-Remake-$VERSION.zip"
rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"

#!/bin/bash
# updater-tool (keygen, public-key, sign, verify) from the AppUpdater package, at the version MacAmp is built with
# (Package.resolved). Xcode checks the package out into DerivedData; the tool is built on first use and after an update.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKOUT="$ROOT/DerivedData/SourcePackages/checkouts/AppUpdater"
SCRATCH="$ROOT/build/AppUpdater"
TOOL="$SCRATCH/release/updater-tool"

if [ ! -d "$CHECKOUT" ]; then
    xcodebuild -quiet -resolvePackageDependencies -project "$ROOT/MacAmp.xcodeproj" -scheme MacAmp \
               -derivedDataPath "$ROOT/DerivedData" >&2
fi
if [ ! -x "$TOOL" ] || [ -n "$(find "$CHECKOUT/Sources" "$CHECKOUT/Package.swift" -newer "$TOOL" | head -1)" ]; then
    swift build -c release --package-path "$CHECKOUT" --scratch-path "$SCRATCH" --product updater-tool >&2
fi
exec "$TOOL" "$@"

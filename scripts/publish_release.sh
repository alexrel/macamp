#!/bin/bash
# Publishes a release prepared by docs/RELEASE.md (local tag vX.Y.Z, build/ files): pushes main and the tag, creates
# the GitHub release with the DMG and the app zip, then hands build/update.json to scripts/publish_update.sh, which
# asks before the one-click update goes live. Run by the owner: it needs `gh auth login`. Nothing is published before
# all checks pass.
#
#   scripts/publish_release.sh 0.13          release, then ask before the update goes live
#   scripts/publish_release.sh 0.13 --check  checks only, publishes nothing
#   scripts/publish_update.sh                the update alone (a release published by hand, a replaced manifest)
set -euo pipefail

REPO="alexrel/macamp"
FEED_URL="https://raw.githubusercontent.com/$REPO/updates/update.json"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
UPDATER_TOOL="$ROOT/scripts/updater-tool.sh"
RELEASE_APP="DerivedData/Build/Products/Release/MacAmp.app"

die() { echo "Error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

json_field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }

check() {
    local mode="$1"
    step "Checking $TAG"
    [ -x "$UPDATER_TOOL" ] || die "$UPDATER_TOOL is missing or not executable"
    git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "no local tag $TAG (docs/RELEASE.md, section 4)"
    git merge-base --is-ancestor "$TAG" main || die "$TAG is not on main"
    git diff --quiet && git diff --cached --quiet || die "uncommitted changes: commit or stash them first"
    local files=("$ZIP" "$MANIFEST" "$RELEASE_APP/Contents/Info.plist" "$DMG" "$NOTES")
    local f
    for f in "${files[@]}"; do [ -e "$f" ] || die "missing $f"; done

    local app_version app_build app_feed key
    app_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$RELEASE_APP/Contents/Info.plist")
    app_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$RELEASE_APP/Contents/Info.plist")
    app_feed=$(/usr/libexec/PlistBuddy -c "Print :AppUpdaterFeedURL" "$RELEASE_APP/Contents/Info.plist")
    key=$(/usr/libexec/PlistBuddy -c "Print :AppUpdaterPublicKey" "$RELEASE_APP/Contents/Info.plist")
    [ "$app_version" = "$VERSION" ] || die "Release app is $app_version, not $VERSION"
    [ "$app_feed" = "$FEED_URL" ] || die "the app reads updates from $app_feed, not $FEED_URL"
    [ "$(json_field "$MANIFEST" version)" = "$VERSION" ] || die "$MANIFEST is not for $VERSION"
    [ "$(json_field "$MANIFEST" build)" = "$app_build" ] || die "$MANIFEST build differs from the app ($app_build)"
    [ "$(json_field "$MANIFEST" url)" = "https://github.com/$REPO/releases/download/$TAG/MacAmp-$VERSION.zip" ] \
        || die "$MANIFEST does not point at the $TAG release zip"
    "$UPDATER_TOOL" verify --manifest "$MANIFEST" --archive "$ZIP" --public-key "$key"
    if [ "$mode" != "check" ]; then
        command -v gh >/dev/null || die "gh is not installed"
        gh auth status >/dev/null 2>&1 || die "gh is not logged in (gh auth login)"
    fi
}

http_code() { curl -sIL -o /dev/null -w '%{http_code}' "$1"; }

publish_release() {
    step "Pushing main and $TAG"
    git push origin main
    git push origin "$TAG"
    step "Creating the GitHub release $TAG"
    gh release create "$TAG" --repo "$REPO" --title "$TAG" --notes-file "$NOTES" --latest "$DMG" "$ZIP"
    local base="https://github.com/$REPO/releases/download/$TAG" name code
    for name in MacAmp.dmg "MacAmp-$VERSION.zip"; do
        code=$(http_code "$base/$name")
        [ "$code" = "200" ] || die "$base/$name answers $code"
        echo "    $name: 200"
    done
    local latest
    # GitHub moves releases/latest after the release is created: seconds, but 0.17 took over a minute
    for _ in $(seq 60); do
        latest=$(curl -sIL -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")
        [[ "$latest" == */tag/"$TAG" ]] && break
        sleep 5
    done
    [[ "$latest" == */tag/"$TAG" ]] || die "releases/latest points at $latest, not $TAG"
    echo "    releases/latest: $TAG"
}

VERSION="${1:-}"
MODE="${2:-}"
[ -n "$VERSION" ] || die "usage: scripts/publish_release.sh X.Y.Z [--check]"
TAG="v$VERSION"
DMG="build/MacAmp.dmg"
ZIP="build/MacAmp-$VERSION.zip"
NOTES="build/RELEASE-$VERSION.md"
MANIFEST="build/update.json"

case "$MODE" in
    --check) check check; echo "All checks passed; nothing published." ;;
    "") check full; publish_release; scripts/publish_update.sh "$MANIFEST" ;;
    *) die "unknown option $MODE" ;;
esac

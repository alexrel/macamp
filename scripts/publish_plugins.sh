#!/bin/bash
# Publishes the plug-ins for one MacAmp version as their own GitHub release, `plugins-X.Y` next to `vX.Y`
# (docs/RELEASE.md, section 5a): every plug-in and preset pack that works with that version, newest of each. Older sets
# stay as they were, so a MacAmp that isn't updated keeps a set that fits it. Run by the owner right before
# scripts/publish_release.sh, so the player's release lands above it in the list: it needs `gh auth login`.
# Nothing is published before all checks pass.
#
#   scripts/publish_plugins.sh 0.16          create the plugins-0.16 release
#   scripts/publish_plugins.sh 0.16 --check  checks only, publishes nothing
set -euo pipefail

REPO="alexrel/macamp"

# The set for the version being released: a new plug-in version means a new name here (docs/RELEASE.md, 5a)
ARCHIVES=(
    MacAmp-FFmpeg-9.0.2.zip
    MacAmp-Modules-0.8.10.zip
    MacAmp-Chiptune-0.6.5.zip
    MacAmp-Lyrics-1.2.zip
    MacAmp-Sleep-Timer-1.4.zip
    MacAmp-Notifications-1.0.zip
    MacAmp-Discord-1.0.zip
    MacAmp-ReplayGain-1.1.zip
    MacAmp-Remote-1.3.zip
    MacAmp-Radio-Recorder-1.3.zip
    MacAmp-Enhancer-1.2.zip
    MacAmp-Enhancer-017-Remake-1.0.zip
    MacAmp-SHOUTcast-Source-1.0.zip
    MacAmp-Auto-Tag-1.1.zip
    MacAmp-Jellyfin-1.1.zip
    MacAmp-Plex-1.0.zip
    MacAmp-Finder-Tags-1.0.zip
    MacAmp-Listening-Stats-1.2.zip
    MacAmp-Audiobooks-1.0.zip
    MacAmp-Track-Notebook-1.0.zip
    MacAmp-Share-Track-1.1.zip
    MacAmp-Art-Info-1.1.zip
    MacAmp-Signal-Processing-Studio-1.1.zip
    MacAmp-AVS-Presets-Winamp295.zip
    MacAmp-MilkDrop-Presets-CreamOfTheCrop.zip
)
# Pages whose plug-in links must point at this version's set
LINKED_DOCS=(README.md guide/README.md guide/plugins/*.md)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

die() { echo "Error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
http_code() { curl -sIL -o /dev/null -w '%{http_code}' "$1"; }

VERSION="${1:-}"
MODE="${2:-}"
[ -n "$VERSION" ] || die "usage: scripts/publish_plugins.sh X.Y [--check]"
PLAYER_TAG="v$VERSION"
TAG="plugins-$VERSION"
NOTES="build/RELEASE-plugins-$VERSION.md"

step "Checking $TAG"
git rev-parse -q --verify "refs/tags/$PLAYER_TAG" >/dev/null || die "no local tag $PLAYER_TAG (docs/RELEASE.md, section 4)"
[ -e "$NOTES" ] || die "missing $NOTES"
for name in "${ARCHIVES[@]}"; do [ -e "build/$name" ] || die "missing build/$name"; done
# Any link to another set (the old shared `plugins` release or an earlier version) is left over
stale=$(grep -n -E "releases/(download|tag)/plugins" "${LINKED_DOCS[@]}" | grep -v -E "releases/(download|tag)/$TAG([/)]|$)" || true)
[ -z "$stale" ] || die "links to another plug-in set (docs/RELEASE.md, section 1):"$'\n'"$stale"
# ...and only to archives of this set: an updated plug-in has a new file name
for name in $(grep -h -o -E "releases/download/$TAG/[^)\" ]+" "${LINKED_DOCS[@]}" | sed 's#.*/##' | sort -u); do
    [[ " ${ARCHIVES[*]} " == *" $name "* ]] || die "a page links to $name, which isn't in this set"
done
if [ "$MODE" = "--check" ]; then
    echo "All checks passed; nothing published."
    exit 0
fi
command -v gh >/dev/null || die "gh is not installed"
gh auth status >/dev/null 2>&1 || die "gh is not logged in (gh auth login)"
! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 || die "$TAG is already published"

step "Tagging $TAG at $PLAYER_TAG"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG" "$PLAYER_TAG"
git push origin "$TAG"

step "Creating the GitHub release $TAG"
# Never latest: releases/latest is the player (the site's DMG link and the update check follow it)
gh release create "$TAG" --repo "$REPO" --verify-tag --title "MacAmp $VERSION plug-ins" --latest=false \
    --notes-file "$NOTES" "${ARCHIVES[@]/#/build/}"
base="https://github.com/$REPO/releases/download/$TAG"
for name in "${ARCHIVES[@]}"; do
    code=$(http_code "$base/$name")
    [ "$code" = "200" ] || die "$base/$name answers $code"
    echo "    $name: 200"
done
latest=$(curl -sIL -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")
[[ "$latest" != */tag/"$TAG" ]] || die "releases/latest became $TAG: set the player's release as latest"
echo "    releases/latest: ${latest##*/} (the player)"
echo "Done: https://github.com/$REPO/releases/tag/$TAG"

#!/bin/bash
# Turns on (or replaces) the one-click update: writes a signed update.json as the only file of the `updates` branch,
# which MacAmp reads from raw.githubusercontent.com (AppUpdaterFeedURL). Before that it downloads the zip the
# manifest points at and checks the signature with the public key from MacAmp/Info.plist, so a manifest for a
# release that is not up yet, or for a different zip, is never published. scripts/publish_release.sh calls it last.
#
#   scripts/publish_update.sh                     publish build/update.json (asks first)
#   scripts/publish_update.sh path/to/update.json publish another manifest
#   scripts/publish_update.sh … --check           checks only, publishes nothing
#   scripts/publish_update.sh … --yes             no question
#   scripts/publish_update.sh --self-test         the branch writing against a throwaway repository
set -euo pipefail

REPO="alexrel/macamp"
BUNDLE_ID="alexrel.MacAmp"
UPDATES_BRANCH="updates"
FEED_FILE="update.json"
FEED_URL="https://raw.githubusercontent.com/$REPO/$UPDATES_BRANCH/$FEED_FILE"
# raw.githubusercontent.com caches files for about five minutes
FEED_WAIT_SECONDS=330
FEED_POLL_SECONDS=15

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
UPDATER_TOOL="$ROOT/../HitScope/Packages/AppUpdater/.build/release/updater-tool"

die() { echo "Error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$1" "$2"; }
live_version() { curl -s "$FEED_URL?nocache=$RANDOM" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("version","") + " (" + d.get("build","") + ")")' 2>/dev/null || echo "none"; }

# Writes a manifest as the only file of a new commit on the updates branch of `remote` (parent: its current tip)
publish_feed() {
    local remote="$1" manifest="$2" message="$3" parent blob tree commit
    git fetch -q "$remote" "+refs/heads/$UPDATES_BRANCH:refs/remotes/$remote/$UPDATES_BRANCH" 2>/dev/null || true
    parent=$(git rev-parse -q --verify "refs/remotes/$remote/$UPDATES_BRANCH" || true)
    blob=$(git hash-object -w "$manifest")
    tree=$(printf '100644 blob %s\t%s\n' "$blob" "$FEED_FILE" | git mktree)
    if [ -n "$parent" ]; then
        commit=$(git commit-tree "$tree" -p "$parent" -m "$message")
    else
        commit=$(git commit-tree "$tree" -m "$message")
    fi
    git push -q "$remote" "$commit:refs/heads/$UPDATES_BRANCH"
    git update-ref "refs/remotes/$remote/$UPDATES_BRANCH" "$commit"
}

self_test() {
    local work
    work=$(mktemp -d "${TMPDIR:-/tmp}/macamp-publish-test.XXXXXX")
    (
        set -e
        export GIT_AUTHOR_NAME=self-test GIT_AUTHOR_EMAIL=self-test@localhost
        export GIT_COMMITTER_NAME=self-test GIT_COMMITTER_EMAIL=self-test@localhost
        git init -q --bare "$work/remote.git"
        git init -q "$work/local"
        cd "$work/local"
        git remote add origin "$work/remote.git"
        echo '{"version":"1"}' > "$work/$FEED_FILE"
        publish_feed origin "$work/$FEED_FILE" "first"
        echo '{"version":"2"}' > "$work/$FEED_FILE"
        publish_feed origin "$work/$FEED_FILE" "second"
        files=$(git --git-dir="$work/remote.git" ls-tree --name-only "$UPDATES_BRANCH")
        count=$(git --git-dir="$work/remote.git" rev-list --count "$UPDATES_BRANCH")
        content=$(git --git-dir="$work/remote.git" show "$UPDATES_BRANCH:$FEED_FILE")
        [ "$files" = "$FEED_FILE" ] || die "self-test: branch holds '$files', expected only $FEED_FILE"
        [ "$count" = "2" ] || die "self-test: $count commits, expected 2"
        [ "$content" = '{"version":"2"}' ] || die "self-test: latest content is '$content'"
    ) || { rm -rf "$work"; exit 1; }
    rm -rf "$work"
    echo "Self-test passed: $UPDATES_BRANCH holds only $FEED_FILE, one commit per update"
}

check() {
    local manifest="$1" version build url key work
    step "Checking $manifest"
    [ -f "$manifest" ] || die "no $manifest (docs/RELEASE.md, section 3a)"
    [ -x "$UPDATER_TOOL" ] || die "updater-tool not found at $UPDATER_TOOL (swift build -c release in HitScope/Packages/AppUpdater)"
    version=$(field "$manifest" version); build=$(field "$manifest" build); url=$(field "$manifest" url)
    [ -n "$version" ] && [ -n "$build" ] && [ -n "$url" ] || die "$manifest has no version, build or url"
    [ "$(field "$manifest" bundleIdentifier)" = "$BUNDLE_ID" ] || die "$manifest is not for $BUNDLE_ID"
    key=$(/usr/libexec/PlistBuddy -c "Print :AppUpdaterPublicKey" MacAmp/Info.plist)
    work=$(mktemp -d "${TMPDIR:-/tmp}/macamp-update-check.XXXXXX")
    echo "    downloading $url"
    if ! curl -fsSL -o "$work/update.zip" "$url"; then rm -rf "$work"; die "$url is not available: publish the release first"; fi
    if ! "$UPDATER_TOOL" verify --manifest "$manifest" --archive "$work/update.zip" --public-key "$key"; then
        rm -rf "$work"; die "the published zip does not match $manifest or its signature"
    fi
    rm -rf "$work"
    NEW="$version ($build)"
}

publish() {
    local manifest="$1" assume_yes="$2" answer live waited=0
    live=$(live_version)
    echo "    live now: $live"
    echo "    new:      $NEW"
    if [ "$assume_yes" != "yes" ]; then
        read -r -p "Publish the one-click update to $NEW now? [y/N] " answer
        [[ "$answer" =~ ^[Yy]$ ]] || { echo "Not published. Later: scripts/publish_update.sh $manifest"; return; }
    fi
    step "Writing $FEED_FILE to the $UPDATES_BRANCH branch"
    publish_feed origin "$manifest" "MacAmp $NEW one-click update"
    step "Waiting for $FEED_URL to serve $NEW (cached up to ~5 minutes)"
    while [ "$waited" -le "$FEED_WAIT_SECONDS" ]; do
        live=$(live_version)
        if [ "$live" = "$NEW" ]; then echo "    live: $NEW"; return; fi
        sleep "$FEED_POLL_SECONDS"; waited=$((waited + FEED_POLL_SECONDS))
    done
    echo "    still serving $live: GitHub's cache; check again in a few minutes"
}

MANIFEST="build/update.json"
MODE="publish"
ASSUME_YES="no"
for arg in "$@"; do
    case "$arg" in
        --self-test) self_test; exit 0 ;;
        --check) MODE="check" ;;
        --yes) ASSUME_YES="yes" ;;
        -*) die "unknown option $arg" ;;
        *) MANIFEST="$arg" ;;
    esac
done

check "$MANIFEST"
if [ "$MODE" = "check" ]; then
    echo "All checks passed for $NEW (live now: $(live_version)); nothing published."
else
    publish "$MANIFEST" "$ASSUME_YES"
fi

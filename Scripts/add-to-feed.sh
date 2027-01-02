#!/usr/bin/env bash
# Puts a release's DMG into the feed folder, where the earlier ones are kept for deltas, and writes the appcast with it
# (make-appcast.sh, whose environment this needs). When that fails the DMG is taken out again, or the one that had its
# name is put back: one left behind would make every later release fail the same way. A version without a channel
# (release-channel.sh) is refused before anything is copied.
# Usage: Scripts/add-to-feed.sh <Zivlet-version.dmg> <feed folder>
set -euo pipefail
SCRIPTS=$(cd "$(dirname "$0")" && pwd)
USAGE="usage: add-to-feed.sh <Zivlet-version.dmg> <feed folder>"
DMG=${1:?$USAGE}
FEED=${2:?$USAGE}
NAME=$(basename "$DMG")
[[ -f "$DMG" && "$NAME" == Zivlet-*.dmg ]] || { echo "error: no DMG at $DMG; $USAGE" >&2; exit 2; }
version=${NAME#Zivlet-}
channel=$("$SCRIPTS/release-channel.sh" "${version%.dmg}")
options=()
if [[ "$channel" == beta ]]; then options=(--channel beta); fi

mkdir -p "$FEED"
chmod 700 "$FEED"
KEPT=$(mktemp -d "${TMPDIR:-/tmp}/zivlet-feed.XXXXXX")
added=0
undo_unless_added() {
    if ((!added)); then
        rm -f "$FEED/$NAME"
        if [[ -f "$KEPT/$NAME" ]]; then cp -p "$KEPT/$NAME" "$FEED/$NAME"; fi
        echo "error: $NAME was not added; the feed is as it was" >&2
    fi
    rm -rf "$KEPT"
}
if [[ -f "$FEED/$NAME" ]]; then cp -p "$FEED/$NAME" "$KEPT/$NAME"; fi
trap undo_unless_added EXIT
cp "$DMG" "$FEED/$NAME"
"$SCRIPTS/make-appcast.sh" ${options[@]+"${options[@]}"} "$FEED"
added=1

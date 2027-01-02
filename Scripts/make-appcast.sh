#!/usr/bin/env bash
# Sparkle appcast for the DMGs in a directory: Sparkle's generate_appcast from the pinned tarball
# (Vendor/sparkle-tools.sh) writes <dir>/appcast.xml with EdDSA-signed items, deltas against the previous two
# versions present, and the release notes of each version (docs/release-notes/<version>.md, copied next to its DMG
# and embedded as Markdown). "Stable" is Sparkle's default channel, so its items carry no channel element and everyone
# is offered them. With --channel beta the new items are in the beta channel, which only a person who turned on "Get
# beta updates" is offered. A feed that would offer a beta to everyone, or a stable version only to beta
# users, is refused. After any failure the old feed is put back. When the newest stable version is an x.y.0, its new
# item is phased:
# Sparkle lets in a seventh of the users each day. Patches and betas go to all at once.
#   SPARKLE_ED_PRIVATE_KEY      the private EdDSA key (passed on standard input), or
#   ZIVLET_SPARKLE_ACCOUNT      a keychain account holding it on the release runner
#   ZIVLET_DOWNLOAD_URL_PREFIX  https:// location the DMGs are downloaded from
# Fails if any item is unsigned (the app lacks SUPublicEDKey). Without a key or location: exit 3.
# Usage: Scripts/make-appcast.sh [--channel beta] <dir-with-dmgs>
set -euo pipefail
source "$(dirname "$0")/env.sh"
USAGE="usage: make-appcast.sh [--channel beta] <dir-with-dmgs>"
CHANNEL=""
if [[ "${1:-}" == --* ]]; then
    [[ "$1" == --channel && "${2:-}" == beta ]] || { echo "$USAGE" >&2; exit 2; }
    CHANNEL=$2
    shift 2
fi
DIR=${1:?$USAGE}
NOTES=${ZIVLET_RELEASE_NOTES_DIR:-$REPO_ROOT/docs/release-notes}
MAX_DELTAS=2
PHASE_SECONDS=86400

[[ -d "$DIR" ]] || { echo "error: $DIR is not a directory" >&2; exit 1; }
dmgs=$(find "$DIR" -maxdepth 1 -name 'Zivlet-*.dmg' | sort)
[[ -n "$dmgs" ]] || { echo "error: no Zivlet-<version>.dmg in $DIR" >&2; exit 1; }
if [[ -z "${SPARKLE_ED_PRIVATE_KEY:-}" && -z "${ZIVLET_SPARKLE_ACCOUNT:-}" ]]; then
    echo "Signing the appcast needs the Sparkle key." >&2
    exit 3
fi
PREFIX=${ZIVLET_DOWNLOAD_URL_PREFIX:-}
if [[ -z "$PREFIX" ]]; then
    echo "The appcast needs the download location, ZIVLET_DOWNLOAD_URL_PREFIX." >&2
    exit 3
fi
[[ "$PREFIX" =~ ^https://[^/[:space:]]+(/[^[:space:]]*)?$ ]] ||
    { echo "error: ZIVLET_DOWNLOAD_URL_PREFIX must be an https:// URL, got [$PREFIX]" >&2; exit 2; }
[[ "$PREFIX" == */ ]] || PREFIX="$PREFIX/"

# The highest version without a suffix among the DMGs.
newest_stable() {
    sed -E 's|.*/Zivlet-(.*)\.dmg$|\1|' <<<"$dmgs" | { grep -E '^[0-9]+(\.[0-9]+)*$' || true; } | sort -V | tail -1
}
# Every item of a version with a suffix (0.3.0-beta.1) is in the beta channel, and no other item is in any.
check_channels() {
    local count index version channel wanted status=0
    count=$(xmllint --xpath 'count(/rss/channel/item)' "$XML")
    for ((index = 1; index <= count; index++)); do
        version=$(xmllint --xpath "string(/rss/channel/item[$index]/*[local-name()='shortVersionString'])" "$XML")
        channel=$(xmllint --xpath "string(/rss/channel/item[$index]/*[local-name()='channel'])" "$XML")
        if [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then wanted=""; else wanted=beta; fi
        [[ "$channel" == "$wanted" ]] && continue
        echo "error: version [$version] would be in the channel [${channel:-stable}], not [${wanted:-stable}];" \
            "the feed stays as it was" >&2
        status=1
    done
    return "$status"
}

ARGS=(--download-url-prefix "$PREFIX" --embed-release-notes --maximum-deltas "$MAX_DELTAS")
if [[ -n "$CHANNEL" ]]; then
    ARGS+=(--channel "$CHANNEL")
elif newest_stable | grep -qE '^[0-9]+\.[0-9]+\.0$'; then
    ARGS+=(--phased-rollout-interval "$PHASE_SECONDS")
fi
XML=$DIR/appcast.xml
BEFORE=$(mktemp -d "${TMPDIR:-/tmp}/zivlet-appcast.XXXXXX")
written=0
# However the script ends, a feed it did not finish is put back, or removed where there was none, and the notes and
# deltas that came with it go.
restore_unless_written() {
    local file
    if ((!written)); then
        rm -f "$XML"
        if [[ -f "$BEFORE/appcast.xml" ]]; then cp -p "$BEFORE/appcast.xml" "$XML"; fi
        for file in "$DIR"/*.delta "$DIR"/Zivlet-*.md; do
            [[ ! -f "$file" ]] || grep -qxF -- "$file" "$BEFORE/names" || rm -f "$file"
        done
    fi
    rm -rf "$BEFORE"
}
find "$DIR" -maxdepth 1 -type f >"$BEFORE/names"
if [[ -f "$XML" ]]; then cp -p "$XML" "$BEFORE/appcast.xml"; fi
trap restore_unless_written EXIT

TOOLS=$("$REPO_ROOT/Vendor/sparkle-tools.sh")
while IFS= read -r dmg; do
    version=$(basename "$dmg" .dmg); version=${version#Zivlet-}
    notes=$DIR/Zivlet-$version.md
    if [[ -f "$NOTES/$version.md" && ! -f "$notes" ]]; then cp "$NOTES/$version.md" "$notes"; fi
done <<<"$dmgs"

if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
    printf '%s\n' "$SPARKLE_ED_PRIVATE_KEY" | "$TOOLS/generate_appcast" --ed-key-file - "${ARGS[@]}" "$DIR"
else
    "$TOOLS/generate_appcast" --account "$ZIVLET_SPARKLE_ACCOUNT" "${ARGS[@]}" "$DIR"
fi

xmllint --noout "$XML" || { echo "error: $XML is not well-formed" >&2; exit 1; }
items=$(xmllint --xpath 'count(//enclosure)' "$XML")
signed=$(xmllint --xpath 'count(//enclosure[@*[local-name()="edSignature"]])' "$XML")
if [[ "$items" != "$signed" || "$items" == "0" ]]; then
    echo "error: $((items - signed)) of $items appcast enclosures are unsigned; Sparkle signs only apps whose" \
        "Info.plist has SUPublicEDKey" >&2
    exit 1
fi
check_channels
written=1
echo "Appcast: $XML ($(xmllint --xpath 'count(/rss/channel/item)' "$XML") items, $signed signed enclosures)"

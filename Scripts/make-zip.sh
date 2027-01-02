#!/usr/bin/env bash
# The app as a ZIP for a release: build/release/Zivlet-<version>.zip, for people who would rather not open a disk image.
# It holds the app as it is, so run this after signing and, in a signed release, after notarize.sh stapled the ticket.
# ditto keeps the links in Sparkle.framework and, in a __MACOSX folder that macOS puts back, extended attributes. The app
# is unpacked again and has to pass the signature gate; if it doesn't, no ZIP is left.
# Usage: Scripts/make-zip.sh <Zivlet.app> <version> [--require-developer-id]
set -euo pipefail
source "$(dirname "$0")/env.sh"
USAGE="usage: make-zip.sh <Zivlet.app> <version> [--require-developer-id]"
APP=${1:?$USAGE}
VERSION=${2:?$USAGE}
GATE=()
if (($# > 2)); then
    [[ "$3" == "--require-developer-id" && $# -eq 3 ]] || { echo "error: $USAGE" >&2; exit 2; }
    GATE=("$3")
fi
[[ -d "$APP/Contents" && "$APP" == *.app ]] || { echo "error: $APP is not an app bundle" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]] || { echo "error: bad version [$VERSION]" >&2; exit 2; }
RELEASE=${ZIVLET_RELEASE_DIR:-$REPO_ROOT/build/release}
ZIP=$RELEASE/Zivlet-$VERSION.zip

mkdir -p "$RELEASE"
STAGING=$(mktemp -d "$RELEASE/.zip.XXXXXX")
trap 'rm -rf "$STAGING"' EXIT
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGING/app.zip"
ditto -x -k "$STAGING/app.zip" "$STAGING/unpacked"
UNPACKED=$STAGING/unpacked/$(basename "$APP")
"$(dirname "$0")/verify-signatures.sh" "$UNPACKED" ${GATE[@]+"${GATE[@]}"} ||
    { echo "error: the app in the ZIP does not pass the signature gate" >&2; exit 1; }
if ((${#GATE[@]})); then
    xcrun stapler validate -q "$UNPACKED" ||
        { echo "error: the app in the ZIP has no stapled ticket; make the ZIP after notarize.sh" >&2; exit 1; }
fi
mv "$STAGING/app.zip" "$ZIP"
echo "ZIP: $ZIP ($(du -k "$ZIP" | cut -f1) KB)"

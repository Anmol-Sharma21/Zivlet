#!/usr/bin/env bash
# The release workflow's steps on this Mac (make release-dry-run): vendor outputs, licence gate, Release
# archive, signing, signature gate, notarization, DMG, ZIP, size gate, corresponding source, SBOM, dSYMs, appcast and
# checksums, all written to build/release. Without --identity the app is signed ad-hoc, and notarization
# and the signed appcast are skipped with a message (the appcast also without SPARKLE_ED_PRIVATE_KEY).
# Usage: Scripts/release-local.sh <version> [--identity <Developer ID Application identity>]
set -euo pipefail
source "$(dirname "$0")/env.sh"
USAGE="usage: release-local.sh <version> [--identity <identity>]"
VERSION=${1:?$USAGE}
IDENTITY=-
if (($# > 1)); then
    [[ "$2" == "--identity" && $# -eq 3 && -n "$3" && "$3" != "-" ]] || { echo "error: $USAGE" >&2; exit 2; }
    IDENTITY=$3
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] ||
    { echo "error: version must look like 1.2.3 or 1.2.3-alpha, got [$VERSION]" >&2; exit 2; }
RELEASE=${ZIVLET_RELEASE_DIR:-$REPO_ROOT/build/release}
APP=$RELEASE/work/Zivlet.app
DMG=$RELEASE/Zivlet-$VERSION.dmg
S=$REPO_ROOT/Scripts
step() { echo "==> $*"; }
signed() { [[ "$IDENTITY" != "-" ]]; }

step "Vendor outputs"; "$REPO_ROOT/Vendor/ensure-native.sh"; "$REPO_ROOT/Vendor/ensure-media.sh"
step "Licence gate"; "$S/licence-gate.sh" --release; "$S/collect-licences.sh"
step "Release archive"; "$S/release-build.sh" "$VERSION"
step "Sign ($IDENTITY)"; "$S/sign-app.sh" "$IDENTITY" "$APP"
step "Signature gate"
if signed; then "$S/verify-signatures.sh" "$APP" --require-developer-id; else "$S/verify-signatures.sh" "$APP"; fi
step "Notarize the app"
if signed; then
    rm -f "$RELEASE/work/Zivlet.zip"
    ditto -c -k --keepParent "$APP" "$RELEASE/work/Zivlet.zip"
    "$S/notarize.sh" "$RELEASE/work/Zivlet.zip" "$APP"
else
    echo "skipped: Notarization needs a Developer ID and a notary key."
fi
step "DMG"
if signed; then "$S/make-dmg.sh" "$APP" "$VERSION" --identity "$IDENTITY"; else "$S/make-dmg.sh" "$APP" "$VERSION"; fi
step "Notarize the DMG"
if signed; then "$S/notarize.sh" "$DMG"; else echo "skipped: no notary key (as above)."; fi
step "ZIP"
if signed; then "$S/make-zip.sh" "$APP" "$VERSION" --require-developer-id; else "$S/make-zip.sh" "$APP" "$VERSION"; fi
step "Size gate"; "$S/size-gate.sh" "$APP" "$DMG"
step "Corresponding source"; "$S/source-bundle.sh" "$VERSION"
step "SBOM"; "$S/sbom.sh" "$VERSION"
step "Appcast"
if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}${ZIVLET_SPARKLE_ACCOUNT:-}" ]]; then
    if "$S/release-channel.sh" "$VERSION" >/dev/null 2>&1; then
        "$S/add-to-feed.sh" "$DMG" "$RELEASE/appcast"
    else
        echo "skipped: $VERSION is neither a stable version nor a beta, so it has no place in the appcast."
    fi
else
    echo "skipped: Signing the appcast needs the Sparkle key."
fi
step "Checksums"; "$S/checksums.sh" "$VERSION"
step "Release files in $RELEASE"
find "$RELEASE" -maxdepth 2 -type f \( -name "*$VERSION*" -o -name appcast.xml -o -name SHA256SUMS \) -exec du -h {} + | sort -k2

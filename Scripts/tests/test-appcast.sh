#!/usr/bin/env bash
# make-appcast.sh stops with a message when the Sparkle key or the download location is missing;
# with a throwaway key (never in a keychain) and two small DMGs it writes a valid appcast whose items and delta are
# EdDSA-signed and whose newest item embeds its release notes; an app without SUPublicEDKey is refused. Betas are in the
# beta channel and nowhere else, whatever order the versions come in, so only a person who opted in is offered one; a
# stable x.y.0 is phased, patches and betas are not.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
APPCAST=$ROOT/Scripts/make-appcast.sh
PREFIX=https://downloads.example.org/zivlet/
clean_env() { env -u SPARKLE_ED_PRIVATE_KEY -u ZIVLET_SPARKLE_ACCOUNT -u ZIVLET_DOWNLOAD_URL_PREFIX "$@"; }

# A throwaway Ed25519 key: a random 32-byte seed (Sparkle's key file format) and its public half from CryptoKit.
head -c 32 /dev/urandom | base64 >"$T/key"
cat >"$T/pub.swift" <<'EOF'
import CryptoKit
import Foundation
let seed = Data(base64Encoded: (readLine() ?? "").trimmingCharacters(in: .whitespaces)) ?? Data()
guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { exit(1) }
print(key.publicKey.rawRepresentation.base64EncodedString())
EOF
PUBLIC=$(swift "$T/pub.swift" <"$T/key") || fail "cannot derive the public key"

fake_dmg() { # <dir> <short version> <build> [public key]
    local app=$T/apps-$3-${4:+k}/Zivlet.app
    mkdir -p "$app/Contents/MacOS"
    printf '#!/bin/sh\necho %s\n' "$2" >"$app/Contents/MacOS/Zivlet"; chmod +x "$app/Contents/MacOS/Zivlet"
    plutil -create xml1 "$app/Contents/Info.plist"
    for kv in "CFBundleIdentifier=app.zivlet.Zivlet" "CFBundleExecutable=Zivlet" "CFBundlePackageType=APPL" \
        "CFBundleShortVersionString=$2" "CFBundleVersion=$3" "LSMinimumSystemVersion=26.0" ${4:+"SUPublicEDKey=$4"}; do
        plutil -insert "${kv%%=*}" -string "${kv#*=}" "$app/Contents/Info.plist"
    done
    codesign --force --sign - "$app" 2>/dev/null
    ZIVLET_RELEASE_DIR=$1 "$ROOT/Scripts/make-dmg.sh" "$app" "$2" >/dev/null
}
mkdir -p "$T/notes"
printf '# Zivlet 0.1.1\n\n- A test note.\n' >"$T/notes/0.1.1.md"
fake_dmg "$T/rel" 0.1.0 1 "$PUBLIC"
fake_dmg "$T/rel" 0.1.1 2 "$PUBLIC"

set +e; out=$(clean_env ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX "$APPCAST" "$T/rel" 2>&1); code=$?; set -e
assert_eq "$code" "3" "exit code without a key"
assert_contains "$out" "Signing the appcast needs the Sparkle key."
set +e; out=$(clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" "$APPCAST" "$T/rel" 2>&1); code=$?; set -e
assert_eq "$code" "3" "exit code without a download location"
assert_contains "$out" "The appcast needs the download location"
assert_fails clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=http://x.example/ \
    "$APPCAST" "$T/rel"

out=$(clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX \
    ZIVLET_RELEASE_NOTES_DIR="$T/notes" "$APPCAST" "$T/rel" 2>&1) || fail "appcast failed: $out"
XML=$T/rel/appcast.xml
xmllint --noout "$XML" || fail "appcast.xml is not well-formed XML"
assert_eq "$(xmllint --xpath 'count(/rss/channel/item)' "$XML")" "2" "items"
assert_eq "$(xmllint --xpath 'count(/rss/channel/item/enclosure[@*[local-name()="edSignature"]])' "$XML")" "2" \
    "signed enclosures"
assert_eq "$(xmllint --xpath 'count(//*[local-name()="deltas"]/enclosure[@*[local-name()="edSignature"]])' "$XML")" \
    "1" "signed deltas"
assert_contains "$(cat "$XML")" "A test note."
assert_contains "$(cat "$XML")" "${PREFIX}Zivlet-0.1.1.dmg"
if grep -q "<sparkle:channel>" "$XML"; then fail "stable is Sparkle's default channel; no channel element expected"; fi
signature=$(xmllint --xpath 'string(/rss/channel/item[1]/enclosure/@*[local-name()="edSignature"])' "$XML")
"$ROOT/Vendor/out/sparkle-tools/bin/sign_update" --verify --ed-key-file "$T/key" "$T/rel/Zivlet-0.1.1.dmg" \
    "$signature" >/dev/null 2>&1 || fail "the DMG signature does not verify with the throwaway key"

# An app without the public key would give an unsigned feed: refused.
fake_dmg "$T/nokey" 0.2.0 3
out=$(clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX "$APPCAST" "$T/nokey" \
    2>&1 || true)
assert_contains "$out" "SUPublicEDKey"
assert_fails clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX \
    "$APPCAST" "$T/nokey"

appcast() {  # <dir or options...>: the script with the throwaway key; its output in $out, its status in $code
    code=0
    out=$(clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX \
        ZIVLET_RELEASE_NOTES_DIR="$T/notes" "$APPCAST" "$@" 2>&1) || code=$?
}
item() {  # <dir> <version> <element>: what the version's item says, empty without the element
    xmllint --xpath "string(//item[*[local-name()='shortVersionString']='$2']/*[local-name()='$3'])" "$1/appcast.xml"
}
expect_item() {  # <dir> <version> <channel> <phasing>
    assert_eq "$(xmllint --xpath "count(//item[*[local-name()='shortVersionString']='$2'])" "$1/appcast.xml")" 1 "$2 items"
    assert_eq "$(item "$1" "$2" channel)" "$3" "channel of $2"
    assert_eq "$(item "$1" "$2" phasedRolloutInterval)" "$4" "phasing of $2"
}

# A minor release after 0.1.0 and 0.1.1 is phased, and only its own item; the patch after it is not.
fake_dmg "$T/rel" 0.2.0 3 "$PUBLIC"
appcast "$T/rel"; assert_eq "$code" 0 "0.2.0: $out"
expect_item "$T/rel" 0.2.0 "" 86400
expect_item "$T/rel" 0.1.0 "" ""
expect_item "$T/rel" 0.1.1 "" ""
fake_dmg "$T/rel" 0.2.1 4 "$PUBLIC"
appcast "$T/rel"; assert_eq "$code" 0 "0.2.1: $out"
expect_item "$T/rel" 0.2.1 "" ""
expect_item "$T/rel" 0.2.0 "" 86400

# A beta is in its channel without phasing, and the stable items stay outside it.
fake_dmg "$T/rel" 0.3.0-beta.1 5 "$PUBLIC"
cp "$T/rel/appcast.xml" "$T/before.xml"
appcast "$T/rel"; assert_eq "$code" 1 "a beta without --channel beta"
assert_contains "$out" "0.3.0-beta.1"
cmp -s "$T/before.xml" "$T/rel/appcast.xml" || fail "a refused run must leave the feed as it was"
appcast --channel beta "$T/rel"; assert_eq "$code" 0 "0.3.0-beta.1: $out"
assert_contains "$(cat "$T/rel/appcast.xml")" "<sparkle:channel>beta</sparkle:channel>"
expect_item "$T/rel" 0.3.0-beta.1 beta ""
expect_item "$T/rel" 0.2.1 "" ""

# The stable version after it, phased although a beta is the newest file but one; the beta keeps its channel.
fake_dmg "$T/rel" 0.3.0 6 "$PUBLIC"
cp "$T/rel/appcast.xml" "$T/before.xml"
appcast --channel beta "$T/rel"; assert_eq "$code" 1 "a stable version with --channel beta"
cmp -s "$T/before.xml" "$T/rel/appcast.xml" || fail "a refused run must leave the feed as it was"
appcast "$T/rel"; assert_eq "$code" 0 "0.3.0: $out"
expect_item "$T/rel" 0.3.0 "" 86400
expect_item "$T/rel" 0.3.0-beta.1 beta ""

# A feed that was lost is not made again with its betas as stable versions, and a first refused run leaves none.
fake_dmg "$T/lost" 0.2.1 4 "$PUBLIC"; fake_dmg "$T/lost" 0.3.0-beta.1 5 "$PUBLIC"
appcast "$T/lost"; assert_eq "$code" 1 "a beta whose item is gone"
assert_no_file "$T/lost/appcast.xml"

for bad in "--channel nightly" "--channel" "--chanel beta"; do
    # shellcheck disable=SC2086
    appcast $bad "$T/rel"; assert_eq "$code" 2 "$bad"
done

mkdir -p "$T/empty"
assert_fails clean_env SPARKLE_ED_PRIVATE_KEY="$(cat "$T/key")" ZIVLET_DOWNLOAD_URL_PREFIX=$PREFIX "$APPCAST" "$T/empty"
echo "PASS test-appcast"

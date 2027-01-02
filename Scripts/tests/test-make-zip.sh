#!/usr/bin/env bash
# make-zip.sh packs the signed app as Zivlet-<version>.zip: the app unpacked from it, with ditto as with unzip, is the
# same files and still passes the signature gate. An app whose seal is broken gets no ZIP. checksums.sh lists it.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
APP=$T/in/Zivlet.app
export ZIVLET_RELEASE_DIR=$T/release

# An app with what a ZIP can lose: a framework's links, rights, a script whose signature is an extended attribute, and
# a name with an accent.
FRAMEWORK=$APP/Contents/Frameworks/Small.framework
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$FRAMEWORK/Versions/A/Resources"
echo 'int main(void) { return 0; }' >"$T/main.c"
echo 'int small(void) { return 1; }' >"$T/small.c"
xcrun clang -o "$APP/Contents/MacOS/Zivlet" "$T/main.c"
xcrun clang -dynamiclib -o "$FRAMEWORK/Versions/A/Small" "$T/small.c"
ln -s A "$FRAMEWORK/Versions/Current"; ln -s Versions/Current/Small "$FRAMEWORK/Small"
ln -s Versions/Current/Resources "$FRAMEWORK/Resources"
printf '#!/bin/sh\nexit 0\n' >"$APP/Contents/Helpers/tool"; chmod 755 "$APP/Contents/Helpers/tool"
echo "text" >"$APP/Contents/Resources/Résumé.txt"
info() {
    plutil -create xml1 "$1"; plutil -insert CFBundleIdentifier -string "$2" "$1"
    plutil -insert CFBundleExecutable -string "$3" "$1"; plutil -insert CFBundlePackageType -string "$4" "$1"
}
info "$APP/Contents/Info.plist" app.zivlet.test Zivlet APPL
info "$FRAMEWORK/Versions/A/Resources/Info.plist" app.zivlet.small Small FMWK
for part in "$FRAMEWORK/Versions/A" "$APP/Contents/Helpers/tool" "$APP"; do
    codesign --force --options runtime --timestamp=none --sign - "$part" 2>/dev/null || fail "cannot sign $part"
done
"$ROOT/Scripts/verify-signatures.sh" "$APP" >/dev/null || fail "the test's own app is not signed well"

out=$("$ROOT/Scripts/make-zip.sh" "$APP" 0.1.0-test 2>&1) || fail "make-zip failed: $out"
ZIP=$T/release/Zivlet-0.1.0-test.zip
assert_file "$ZIP"
assert_contains "$out" "Zivlet-0.1.0-test.zip"
assert_eq "$(find "$T/release" -mindepth 1 | wc -l | tr -d ' ')" 1 "files left in the release folder"

mkdir "$T/ditto" "$T/unzip"
ditto -x -k "$ZIP" "$T/ditto"
/usr/bin/unzip -q "$ZIP" -d "$T/unzip"
assert_eq "$(ls "$T/ditto")" "Zivlet.app" "what the ZIP holds"
"$ROOT/Scripts/verify-signatures.sh" "$T/ditto/Zivlet.app" >/dev/null || fail "the unpacked app's signature is broken"
codesign --verify --strict --deep "$T/ditto/Zivlet.app" || fail "the unpacked app does not verify"
diff -r --no-dereference "$APP" "$T/ditto/Zivlet.app" || fail "the unpacked app differs"
assert_eq "$(readlink "$T/ditto/Zivlet.app/Contents/Frameworks/Small.framework/Versions/Current")" A "framework link"
# unzip leaves extended attributes in __MACOSX, such as the signature of the script; programs and links are whole.
codesign --verify --strict "$T/unzip/Zivlet.app/Contents/Frameworks/Small.framework" || fail "unzip breaks a framework"

# Changed after it was signed: refused, and no ZIP stays behind.
echo more >>"$APP/Contents/Resources/Résumé.txt"
set +e; out=$("$ROOT/Scripts/make-zip.sh" "$APP" 0.1.0-broken 2>&1); code=$?; set -e
[[ $code -ne 0 ]] || fail "make-zip took an app with a broken seal"
assert_contains "$out" "the app's seal is broken"
assert_eq "$(ls "$T/release")" "Zivlet-0.1.0-test.zip" "no ZIP of the broken app"
assert_fails "$ROOT/Scripts/make-zip.sh" "$T/in/Missing.app" 0.1.0
assert_fails "$ROOT/Scripts/make-zip.sh" "$APP" "../x"
assert_fails "$ROOT/Scripts/make-zip.sh" "$APP" 0.1.0 --unknown

# The checksums are of every release file of this version and nothing else, and can be checked where the files are.
echo other >"$T/release/Zivlet-0.1.0-test2.dmg"; echo note >"$T/release/notes 0.1.0-test.txt"
echo bom >"$T/release/zivlet-0.1.0-test.spdx.json"; echo delta >"$T/release/Zivlet12-11.delta"
assert_fails "$ROOT/Scripts/checksums.sh" 0.1.0-test # There is no DMG yet.
echo dmg >"$T/release/Zivlet-0.1.0-test.dmg"; echo old >"$T/release/Zivlet-0.0.9.dmg"
echo feed >"$T/release/appcast.xml"; mkdir "$T/release/work"; echo x >"$T/release/work/Zivlet-0.1.0-test.zip"
"$ROOT/Scripts/checksums.sh" 0.1.0-test >/dev/null || fail "checksums failed"
assert_eq "$(awk '{ print $2 }' "$T/release/SHA256SUMS" | tr '\n' ' ')" \
    "Zivlet-0.1.0-test.dmg Zivlet-0.1.0-test.zip zivlet-0.1.0-test.spdx.json appcast.xml Zivlet12-11.delta " "files with a checksum"
(cd "$T/release" && shasum -a 256 -c SHA256SUMS >/dev/null) || fail "SHA256SUMS does not check"
assert_fails "$ROOT/Scripts/checksums.sh" 9.9.9
assert_fails "$ROOT/Scripts/checksums.sh" 0.1.0 # Only part of a name.

# Both ways to make a release pack the app after it was stapled, and list the ZIP and the checksums.
for file in Scripts/release-local.sh .github/workflows/release.yml; do
    order=$(grep -oE 'Scripts/(notarize|make-zip|checksums)\.sh|\$S/(notarize|make-zip|checksums)\.sh' "$ROOT/$file" |
        sed 's|.*/||' | uniq | tr '\n' ' ')
    [[ "$order" == "notarize.sh "*"make-zip.sh checksums.sh " ]] || fail "$file: wrong order: $order"
done
echo "PASS test-make-zip"

#!/usr/bin/env bash
# check-bundle.sh: helpers in Contents/Helpers, their libraries in Contents/Frameworks, only @rpath and OS
# dependencies, LC_RPATH @executable_path/../Frameworks, and a helper that runs from inside the bundle; the worker
# in Contents/XPCServices with its identifier and only OS or bundle dependencies, none of them a TLS
# or crypto library; qpdf's and the Office engine's code in the worker and nowhere in the app;
# the same for libarchive, with Zivlet's NFC patch; the command-line tool beside
# the app's own executable, signed as itself.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STAGE=$ROOT/Vendor/out/media-stage
[[ -x "$STAGE/Helpers/ffmpeg" ]] || fail "no media stage; run make vendor first"
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
# A worker that carries qpdf's message text, the Office transform's name and the archive patch's marker, one without
# each, one with each alone, and an app and a worker without them.
carrier() {  # name, text...
    local name=$1; shift
    { printf 'const char *m[] = {'; printf '"%s",' "$@"; printf '};\nint main(int c, char **v) { return m[c - 1][0] == 0; }\n'; } \
        >"$T/$name.c"
    cc -o "$T/$name" "$T/$name.c"
}
QPDF_TEXT="unsupported encryption filter"
OFFICE_TEXT="Microsoft.Container.EncryptionTransform"
ARCHIVE_TEXT=zivlet-nfc-names-1
carrier worker "$QPDF_TEXT" "$OFFICE_TEXT" "$ARCHIVE_TEXT"
carrier no-office "$QPDF_TEXT" "$ARCHIVE_TEXT"
carrier no-archive "$QPDF_TEXT" "$OFFICE_TEXT"
carrier qpdf-only "$QPDF_TEXT"
carrier office-only "$OFFICE_TEXT"
carrier archive-only "$ARCHIVE_TEXT"
printf 'int main(void) { return 0; }\n' >"$T/plain.c"
cc -o "$T/plain" "$T/plain.c"
tool() { # the command-line tool: a file, an identifier
    cp "$1" "$T/Fake.app/Contents/MacOS/zivlet-cli"
    codesign --force --sign - --identifier "${2:-app.zivlet.Zivlet.cli}" "$T/Fake.app/Contents/MacOS/zivlet-cli" 2>/dev/null
}
sandbox() { # an XPC service, and the entitlements to sign it with (none without a second word)
    codesign --force --sign - ${2:+--entitlements "$2"} "$T/Fake.app/Contents/XPCServices/$1.xpc" 2>/dev/null
}
entitlements() { # a file with the sandbox and one more entitlement: its name, a plutil type and a value
    plutil -create xml1 "$T/more.plist"
    plutil -insert 'com\.apple\.security\.app-sandbox' -bool true "$T/more.plist"
    plutil -insert "${1//./\\.}" "$2" "$3" "$T/more.plist"
    echo "$T/more.plist"
}
fake() { # a fresh fake app built from the stage, with a tiny worker
    rm -rf "$T/Fake.app"; mkdir -p "$T/Fake.app/Contents"
    cp -R "$STAGE/Helpers" "$STAGE/Frameworks" "$T/Fake.app/Contents/"
    local xpc=$T/Fake.app/Contents/XPCServices/ZivletWorker.xpc/Contents
    mkdir -p "$xpc/MacOS" "$T/Fake.app/Contents/MacOS"; cp "$T/worker" "$xpc/MacOS/ZivletWorker"
    plutil -create xml1 "$xpc/Info.plist"
    plutil -insert CFBundleIdentifier -string "${1:-app.zivlet.Zivlet.Worker}" "$xpc/Info.plist"
    plutil -insert CFBundleExecutable -string ZivletWorker "$xpc/Info.plist"
    sandbox ZivletWorker "$ROOT/Config/ZivletWorker.entitlements"
    local grants=$T/Fake.app/Contents/XPCServices/ZivletGrants.xpc/Contents
    mkdir -p "$grants/MacOS"; cp "$T/plain" "$grants/MacOS/ZivletGrants"
    plutil -create xml1 "$grants/Info.plist"
    plutil -insert CFBundleIdentifier -string app.zivlet.Zivlet.Grants "$grants/Info.plist"
    plutil -insert CFBundleExecutable -string ZivletGrants "$grants/Info.plist"
    sandbox ZivletGrants "$ROOT/Config/ZivletGrants.entitlements"
    cp "$T/plain" "$T/Fake.app/Contents/MacOS/Zivlet"
    tool "$T/plain"
    local appex=$T/Fake.app/Contents/PlugIns/ZivletFinder.appex
    mkdir -p "$appex/Contents/MacOS" "$appex/Contents/Resources"
    cp "$T/plain" "$appex/Contents/MacOS/ZivletFinder"
    cp "$ROOT"/Extensions/FinderMenu/Templates/Blank.* "$appex/Contents/Resources/"
    plutil -create xml1 "$appex/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string app.zivlet.Zivlet.Finder "$appex/Contents/Info.plist"
    codesign --force --sign - --entitlements "${2:-$ROOT/Config/ZivletFinder.entitlements}" "$appex" 2>/dev/null
}
WORKER_BIN=Fake.app/Contents/XPCServices/ZivletWorker.xpc/Contents/MacOS/ZivletWorker
check() { "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app" 2>&1 || true; }

fake; "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app" >/dev/null || fail "a complete fake bundle must pass"

fake; rm "$T/Fake.app/Contents/Helpers/ffprobe"
assert_contains "$(check)" "ffprobe"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake; install_name_tool -change @rpath/libavutil.61.dylib /opt/homebrew/lib/libavutil.61.dylib \
    "$T/Fake.app/Contents/Helpers/ffmpeg" 2>/dev/null
assert_contains "$(check)" "/opt/homebrew/lib/libavutil"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake; rm -rf "$T/Fake.app/Contents/XPCServices"
assert_contains "$(check)" "ZivletWorker.xpc is missing"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake; install_name_tool -change /usr/lib/libSystem.B.dylib /opt/homebrew/lib/libSystem.B.dylib "$T/$WORKER_BIN" 2>/dev/null
assert_contains "$(check)" "/opt/homebrew/lib/libSystem"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# The worker runs qpdf with its native crypto: no system or bundled OpenSSL, LibreSSL or GnuTLS.
fake; install_name_tool -change /usr/lib/libSystem.B.dylib /usr/lib/libcrypto.46.dylib "$T/$WORKER_BIN" 2>/dev/null
assert_contains "$(check)" "ZivletWorker loads /usr/lib/libcrypto.46.dylib (no OpenSSL or GnuTLS in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# qpdf runs only in the worker: a worker without it, or an app with it, is refused.
fake; cp "$T/plain" "$T/$WORKER_BIN"
assert_contains "$(check)" "ZivletWorker has no qpdf code"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; cp "$T/qpdf-only" "$T/Fake.app/Contents/MacOS/Zivlet"
assert_contains "$(check)" "Contents/MacOS/Zivlet has qpdf code (it belongs only in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# So does the Office engine.
fake; cp "$T/no-office" "$T/$WORKER_BIN"
assert_contains "$(check)" "ZivletWorker has no Office engine"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; cp "$T/office-only" "$T/Fake.app/Contents/MacOS/Zivlet"
assert_contains "$(check)" "Contents/MacOS/Zivlet has the Office engine (it belongs only in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# So does libarchive, and only the patched one.
fake; cp "$T/no-archive" "$T/$WORKER_BIN"
assert_contains "$(check)" "ZivletWorker has no patched libarchive code"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; cp "$T/archive-only" "$T/Fake.app/Contents/MacOS/Zivlet"
assert_contains "$(check)" "Contents/MacOS/Zivlet has libarchive code (it belongs only in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake app.zivlet.Other
assert_contains "$(check)" "app.zivlet.Other"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# Finder's extension: present, sandboxed (macOS ignores it otherwise), with every blank document.
fake; rm -rf "$T/Fake.app/Contents/PlugIns"
assert_contains "$(check)" "ZivletFinder.appex is missing"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake app.zivlet.Zivlet.Worker "$ROOT/Config/Zivlet.entitlements"
assert_contains "$(check)" "ZivletFinder.appex is not sandboxed"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; rm "$T/Fake.app/Contents/PlugIns/ZivletFinder.appex/Contents/Resources/Blank.pptx"
assert_contains "$(check)" "has no Blank.pptx"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# The command-line tool: present, signed with its own identifier (the worker answers it and the app), with only OS or
# bundle dependencies, and without the code that reads untrusted files.
fake; rm "$T/Fake.app/Contents/MacOS/zivlet-cli"
assert_contains "$(check)" "Contents/MacOS/zivlet-cli is missing"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; tool "$T/plain" zivlet-cli
assert_contains "$(check)" "zivlet-cli is signed as [zivlet-cli] (want app.zivlet.Zivlet.cli"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
# Not the app's identifier either: macOS would lend the app's folder permissions to whoever starts the tool.
fake; tool "$T/plain" app.zivlet.Zivlet
assert_contains "$(check)" "zivlet-cli is signed as [app.zivlet.Zivlet] (want app.zivlet.Zivlet.cli"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; tool "$T/qpdf-only"
assert_contains "$(check)" "Contents/MacOS/zivlet-cli has qpdf code (it belongs only in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; tool "$T/office-only"
assert_contains "$(check)" "Contents/MacOS/zivlet-cli has the Office engine (it belongs only in the worker)"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; install_name_tool -change /usr/lib/libSystem.B.dylib /opt/homebrew/lib/libSystem.B.dylib \
    "$T/Fake.app/Contents/MacOS/zivlet-cli" 2>/dev/null
assert_contains "$(check)" "Contents/MacOS/zivlet-cli loads /opt/homebrew/lib/libSystem"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake; rm "$T/Fake.app/Contents/Frameworks/libswresample.7.dylib"
assert_contains "$(check)" "libswresample.7.dylib"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

fake; install_name_tool -rpath @executable_path/../Frameworks @loader_path/elsewhere \
    "$T/Fake.app/Contents/Helpers/ffprobe" 2>/dev/null
assert_contains "$(check)" "LC_RPATH"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"

# The real Debug app after make app: the bundled ffmpeg resolves its libraries inside the bundle and runs.
APP=$ROOT/build/DerivedData/Build/Products/Debug/Zivlet.app
[[ -d "$APP" ]] || fail "no Debug app; run make app first"
out=$("$ROOT/Scripts/check-bundle.sh" "$APP")
assert_contains "$out" "Bundle OK: 2 helpers, 7 libraries, 1 worker, 1 grants helper, 1 Finder extension"
"$APP/Contents/Helpers/ffmpeg" -hide_banner -version | head -1 | grep -q "ffmpeg version 9.0.2" ||
    fail "the bundled ffmpeg does not run from the app"
# Exactly the entitlements each part needs.
fake; sandbox ZivletWorker
assert_contains "$(check)" "ZivletWorker.xpc has entitlements none"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; sandbox ZivletWorker "$(entitlements com.apple.security.network.client -bool true)"
assert_contains "$(check)" 'ZivletWorker.xpc has entitlements {"com.apple.security.app-sandbox":true,"com.apple.security.network.client":true}'
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; sandbox ZivletWorker "$ROOT/Config/ZivletGrants.entitlements"
assert_contains "$(check)" "ZivletWorker.xpc has entitlements"
fake; sandbox ZivletGrants "$ROOT/Config/ZivletFinder.entitlements" # the same right, but to write
assert_contains "$(check)" "ZivletGrants.xpc has entitlements"
assert_fails "$ROOT/Scripts/check-bundle.sh" "$T/Fake.app"
fake; rm -r "$T/Fake.app/Contents/XPCServices/ZivletGrants.xpc"
assert_contains "$(check)" "ZivletGrants.xpc is missing"
fake; codesign --force --sign - --identifier app.zivlet.Zivlet.cli --entitlements "$ROOT/Config/ZivletWorker.entitlements" \
    "$T/Fake.app/Contents/MacOS/zivlet-cli" 2>/dev/null
assert_contains "$(check)" "zivlet-cli has entitlements"
fake; cp "$T/qpdf-only" "$T/Fake.app/Contents/XPCServices/ZivletGrants.xpc/Contents/MacOS/ZivletGrants"
sandbox ZivletGrants "$ROOT/Config/ZivletGrants.entitlements"
assert_contains "$(check)" "ZivletGrants has qpdf code"
echo "PASS test-check-bundle"

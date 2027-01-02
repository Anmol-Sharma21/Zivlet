#!/usr/bin/env bash
# sign-app.sh signs inside-out with the hardened runtime; verify-signatures.sh checks every Mach-O, reports ad-hoc
# signatures without failing, refuses a modified library, and demands a Developer ID when asked to.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
APP=$ROOT/build/DerivedData/Build/Products/Debug/Zivlet.app
[[ -x "$APP/Contents/Helpers/ffmpeg" ]] || fail "no Debug app with helpers; run make vendor app first"
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
ditto "$APP" "$T/Zivlet.app"
# sign-app.sh must sign the worker itself, not rely on Xcode's signature.
codesign --remove-signature "$T/Zivlet.app/Contents/XPCServices/ZivletWorker.xpc/Contents/MacOS/ZivletWorker"
codesign --remove-signature "$T/Zivlet.app/Contents/XPCServices/ZivletGrants.xpc/Contents/MacOS/ZivletGrants"
codesign --remove-signature "$T/Zivlet.app/Contents/MacOS/zivlet-cli"

"$ROOT/Scripts/sign-app.sh" - "$T/Zivlet.app" >/dev/null
out=$("$ROOT/Scripts/verify-signatures.sh" "$T/Zivlet.app") || fail "verify failed on a freshly signed app: $out"
assert_contains "$out" "report-only: ad-hoc signature"
info=$(codesign -dv "$T/Zivlet.app/Contents/Helpers/ffmpeg" 2>&1)
assert_contains "$info" "flags=0x10002(adhoc,runtime)"
assert_contains "$info" "Identifier=app.zivlet.helper.ffmpeg"
"$T/Zivlet.app/Contents/Helpers/ffmpeg" -hide_banner -version | grep -q "ffmpeg version" ||
    fail "the re-signed helper does not run"
# The worker is signed with its identifier, the hardened runtime and the App Sandbox alone.
WORKER=$T/Zivlet.app/Contents/XPCServices/ZivletWorker.xpc
worker_info=$(codesign -dv "$WORKER" 2>&1)
assert_contains "$worker_info" "flags=0x10002(adhoc,runtime)"
assert_contains "$worker_info" "Identifier=app.zivlet.Zivlet.Worker"
entitlements() { codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert json -r -o - - | tr -d ' \n'; }
assert_eq "$(entitlements "$WORKER")" '{"com.apple.security.app-sandbox":true}' "worker entitlements"
# The grants helper reads and never writes.
GRANTS=$T/Zivlet.app/Contents/XPCServices/ZivletGrants.xpc
assert_eq "$(codesign -dv "$GRANTS" 2>&1 | awk -F= '/^Identifier=/ { print $2 }')" "app.zivlet.Zivlet.Grants" "helper identifier"
READ_ONLY='"com.apple.security.temporary-exception.files.absolute-path.read-only":["\/"]'
assert_eq "$(entitlements "$GRANTS")" "{\"com.apple.security.app-sandbox\":true,$READ_ONLY}" "helper entitlements"
# The command-line tool carries its own identifier, which the worker knows and macOS does not take for the app, and no
# entitlements.
TOOL=$T/Zivlet.app/Contents/MacOS/zivlet-cli
tool_info=$(codesign -dv "$TOOL" 2>&1)
assert_contains "$tool_info" "flags=0x10002(adhoc,runtime)"
assert_eq "$(awk -F= '/^Identifier=/ { print $2 }' <<<"$tool_info")" "app.zivlet.Zivlet.cli" "tool identifier"
assert_eq "$(codesign -d --entitlements - --xml "$TOOL" 2>/dev/null | wc -c | tr -d ' ')" "0" "tool entitlements"
codesign --verify --strict --deep "$T/Zivlet.app" || fail "the signed app's seal is broken"
app_info=$(codesign -dv "$T/Zivlet.app" 2>&1)
assert_contains "$app_info" "runtime"

out=$("$ROOT/Scripts/verify-signatures.sh" "$T/Zivlet.app" --require-developer-id 2>&1 || true)
assert_contains "$out" "Developer ID signature required"
# The ad-hoc app turns library validation off (to load the ad-hoc Sparkle.framework); a release must not.
assert_contains "$out" "library validation is off"
assert_fails "$ROOT/Scripts/verify-signatures.sh" "$T/Zivlet.app" --require-developer-id

# --nested-only leaves the app's own signature alone.
before=$(codesign -dvvv "$T/Zivlet.app" 2>&1 | grep '^CDHash=')
"$ROOT/Scripts/sign-app.sh" --nested-only - "$T/Zivlet.app" >/dev/null
assert_eq "$(codesign -dvvv "$T/Zivlet.app" 2>&1 | grep '^CDHash=')" "$before" "app CDHash after --nested-only"

ditto "$T/Zivlet.app" "$T/Unsigned.app"
codesign --remove-signature "$T/Unsigned.app/Contents/XPCServices/ZivletWorker.xpc/Contents/MacOS/ZivletWorker"
out=$("$ROOT/Scripts/verify-signatures.sh" "$T/Unsigned.app" 2>&1 || true)
assert_contains "$out" "ZivletWorker"
assert_fails "$ROOT/Scripts/verify-signatures.sh" "$T/Unsigned.app"

printf 'x' >> "$T/Zivlet.app/Contents/Frameworks/libavutil.61.dylib"
out=$("$ROOT/Scripts/verify-signatures.sh" "$T/Zivlet.app" 2>&1 || true)
assert_contains "$out" "libavutil.61.dylib"
assert_fails "$ROOT/Scripts/verify-signatures.sh" "$T/Zivlet.app"
assert_fails "$ROOT/Scripts/sign-app.sh" - "$T/missing.app"
echo "PASS test-signatures"

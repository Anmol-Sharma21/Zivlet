#!/usr/bin/env bash
# check-release-paths.sh --scan-only: a Release binary must not carry the Drop Box's debug flags,
# -ZivletBoxPreview (made-up boxes), -ZivletBoxDemo (a demo box) or -ZivletTrayPreview (a made-up tray), nor the
# drag-trace recorder's -ZivletRecordDragTraces, as it must not carry the island's preview flag.
# The same for the password sheet states' flag, the fake Suggest generator and the tool demos' flags.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT

cp /usr/bin/true "$T/clean"
"$ROOT/Scripts/check-release-paths.sh" --scan-only "$T/clean" >/dev/null || fail "a clean binary passes the scans"

for flag in -ZivletBoxPreview -ZivletBoxDemo -ZivletTrayPreview -ZivletRecordDragTraces -ZivletIslandPreview \
    selfKillForTesting setIdleForTesting probeConfinementForTesting -ZivletWorkerSmoke -ZivletWorkerIdleSeconds -ZivletCopyTextDemo \
    -ZivletTextStates -ZivletBoxBusyDemo -ZivletPasswordStates FakeSuggester -ZivletProtectDemo -ZivletQRDemo \
    -ZivletLockedInputDemo -ZivletToolStates -ZivletArchiveDemo; do
    cp /usr/bin/true "$T/with$flag"
    printf '%s\0' "$flag" >>"$T/with$flag"
    status=0; out=$("$ROOT/Scripts/check-release-paths.sh" --scan-only "$T/with$flag" 2>&1) || status=$?
    assert_eq "$status" "1" "a binary with $flag is refused"
    assert_contains "$out" "$flag"
done
echo "PASS test-release-flags"

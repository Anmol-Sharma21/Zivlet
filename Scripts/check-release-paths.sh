#!/usr/bin/env bash
# A Release build must not contain a Homebrew tool path, so it can never pick up an unbundled
# ffmpeg. Builds the Release app into build/ReleaseCheck, scans every Mach-O file in it, then checks the bundled
# helpers and their libraries (Scripts/check-bundle.sh), every signature (report-only while
# ad-hoc) and the installed size.
# The same scan refuses what only a Debug build may hold, so a shipped build can never show made-up jobs or answer a
# test: the launch flags of the island preview, the Drop Box's debug views, the drag-trace recorder, the worker's
# smoke run and the demos; the worker's smoke requests; and the fake password generator. The lists below name them.
# Usage: Scripts/check-release-paths.sh              build and check the Release app
#        Scripts/check-release-paths.sh --scan-only FILE   only the scans, on one file (script tests)
source "$(dirname "$0")/env.sh"
PREVIEW_FLAG="-ZivletIslandPreview"
BOX_FLAGS=("-ZivletBoxPreview" "-ZivletBoxDemo" "-ZivletTrayPreview" "-ZivletBoxBusyDemo")
TRACE_FLAG="-ZivletRecordDragTraces"
# The worker's DEBUG smoke requests; their Codable case names are the markers.
WORKER_MARKERS=("selfKillForTesting" "setIdleForTesting" "probeConfinementForTesting" "-ZivletWorkerSmoke" "-ZivletWorkerIdleSeconds")
# The Copy Text demo and the text states screenshots.
TEXT_FLAGS=("-ZivletCopyTextDemo" "-ZivletTextStates")
# The password sheet screenshots and the fake Suggest generator.
PASSWORD_MARKERS=("-ZivletPasswordStates" "FakeSuggester")
# LOCK · UNLOCK, Read QR and the locked-input demos, and the tool window screenshots.
TOOL_DEMO_FLAGS=("-ZivletProtectDemo" "-ZivletQRDemo" "-ZivletLockedInputDemo" "-ZivletToolStates"
    "-ZivletArchiveDemo")

# Prints what is wrong with one Mach-O file; exits 1 when anything is. Every byte is searched (grep -a), also data
# after the last segment, which strings skips in a universal file.
scan_file() {
    local file=$1 label=$2 found=0
    if LC_ALL=C grep -aoE "(/opt/homebrew|/usr/local/bin)[[:graph:]]*" "$file"; then
        echo "error: Homebrew path in $label" >&2
        found=1
    fi
    if LC_ALL=C grep -qaF -- "$PREVIEW_FLAG" "$file"; then
        echo "error: the island preview flag $PREVIEW_FLAG is in $label (Release must not show made-up jobs)" >&2
        found=1
    fi
    local flag
    for flag in "${BOX_FLAGS[@]}"; do
        if LC_ALL=C grep -qaF -- "$flag" "$file"; then
            echo "error: the Drop Box debug flag $flag is in $label (Release must not show made-up boxes)" >&2
            found=1
        fi
    done
    if LC_ALL=C grep -qaF -- "$TRACE_FLAG" "$file"; then
        echo "error: the drag-trace recorder flag $TRACE_FLAG is in $label (Release must not record drags)" >&2
        found=1
    fi
    for flag in "${WORKER_MARKERS[@]}"; do
        if LC_ALL=C grep -qaF -- "$flag" "$file"; then
            echo "error: the worker's debug request $flag is in $label (Release must not kill or retime its worker)" >&2
            found=1
        fi
    done
    for flag in "${TEXT_FLAGS[@]}"; do
        if LC_ALL=C grep -qaF -- "$flag" "$file"; then
            echo "error: the Copy Text debug flag $flag is in $label (Release must not run demos)" >&2
            found=1
        fi
    done
    for flag in "${PASSWORD_MARKERS[@]}"; do
        if LC_ALL=C grep -qaF -- "$flag" "$file"; then
            echo "error: the password sheet's debug marker $flag is in $label (Release must not fake Suggest)" >&2
            found=1
        fi
    done
    for flag in "${TOOL_DEMO_FLAGS[@]}"; do
        if LC_ALL=C grep -qaF -- "$flag" "$file"; then
            echo "error: the demo flag $flag is in $label (Release must not run demos)" >&2
            found=1
        fi
    done
    return "$found"
}

if [[ "${1:-}" == --scan-only ]]; then
    file=${2:?--scan-only needs a file}
    [[ -f "$file" ]] || { echo "error: no file $file" >&2; exit 2; }
    scan_file "$file" "$file"
    exit $?
fi

cd "$REPO_ROOT"
DERIVED="$REPO_ROOT/build/ReleaseCheck"
LOG="$DERIVED/xcodebuild.log"
APP="$DERIVED/Build/Products/Release/Zivlet.app"
/opt/homebrew/bin/xcodegen generate --spec project.yml >/dev/null
# A stale app from an earlier run must never be scanned in place of this build's.
rm -rf "$DERIVED/Build/Products"
mkdir -p "$DERIVED"
if ! xcodebuild -project Zivlet.xcodeproj -scheme Zivlet -configuration Release -derivedDataPath "$DERIVED" \
    CODE_SIGN_IDENTITY=- build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | grep -v -e DVTPlugIn -e CoreSimulator >&2 || true
    echo "error: Release build failed (full log: $LOG)" >&2
    exit 1
fi
if [[ ! -d "$APP" ]]; then echo "error: Release build reported success but $APP is missing" >&2; exit 1; fi
found=0
while IFS= read -r -d '' file; do
    if file -b "$file" | grep -q "Mach-O"; then
        scan_file "$file" "${file#"$APP/"}" || found=1
    fi
done < <(find "$APP" -type f -print0)
if (( found )); then exit 1; fi
echo "Release build contains no Homebrew path, no island preview, no Drop Box debug flag, no drag recorder and no worker debug request."
"$REPO_ROOT/Scripts/check-bundle.sh" "$APP"
"$REPO_ROOT/Scripts/verify-signatures.sh" "$APP"
"$REPO_ROOT/Scripts/size-gate.sh" "$APP"

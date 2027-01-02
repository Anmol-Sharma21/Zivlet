#!/usr/bin/env bash
# The app carries ffmpeg and ffprobe in Contents/Helpers and every library they load in Contents/Frameworks.
# Fails when a helper is missing, names a dependency outside @rpath/, /usr/lib/ and /System/Library/, needs an
# @rpath library the bundle lacks, or has an LC_RPATH other than @executable_path/../Frameworks; then runs the
# bundled ffmpeg, which proves the rpath resolves inside the bundle. The worker must be in
# Contents/XPCServices/ZivletWorker.xpc with identifier app.zivlet.Zivlet.Worker, and load only OS or bundle code;
# no TLS or crypto library either (qpdf runs there with its native crypto), qpdf's code is in the worker,
# and none of it is in the app's own binary (untrusted PDFs never reach qpdf inside the app). The
# same for the Office engine, and for libarchive, which must carry Zivlet's NFC patch.
# The worker has the App Sandbox and no other entitlement, the grants helper besides only the right to read, and
# the command-line tool none.
# Finder's extension must be in Contents/PlugIns, sandboxed (macOS ignores it otherwise), load only OS code, and hold
# every blank document New File copies. The command-line tool must be there, signed with its own identifier, load only
# OS or bundle code, and hold none of the worker's engines.
# Usage: Scripts/check-bundle.sh <Zivlet.app>
set -euo pipefail
APP=${1:?usage: check-bundle.sh <app>}
HELPERS="ffmpeg ffprobe"
RPATH="@executable_path/../Frameworks"
WORKER=XPCServices/ZivletWorker.xpc
WORKER_ID=app.zivlet.Zivlet.Worker
# Makes the worker's read-only grants.
GRANTS=XPCServices/ZivletGrants.xpc
GRANTS_ID=app.zivlet.Zivlet.Grants
# Exactly what each is signed with, as sorted JSON; anything more would open what the sandbox closes.
WORKER_ENTITLEMENTS='{"com.apple.security.app-sandbox":true}'
GRANTS_ENTITLEMENTS='{"com.apple.security.app-sandbox":true,"com.apple.security.temporary-exception.files.absolute-path.read-only":["/"]}'
FINDER=PlugIns/ZivletFinder.appex
FINDER_ID=app.zivlet.Zivlet.Finder
# The command-line tool lies beside the app's own executable, as only there do its main bundle and with it the worker
# resolve; not named zivlet, which is Zivlet on a disk that ignores case. The worker answers this
# identifier and the app's; the app's would also bring the app's folder permissions.
TOOL=MacOS/zivlet-cli
TOOL_ID=app.zivlet.Zivlet.cli
TEMPLATES="docx xlsx pptx pages numbers"
# A message of qpdf's document reader (QPDF_encryption.cc), so the check holds when a Release build strips symbols.
QPDF_MARKER="unsupported encryption filter"
# The transform's name that the Office engine reads and writes (DataSpaces.swift).
OFFICE_MARKER="Microsoft.Container.EncryptionTransform"
# The string Vendor/patches/libarchive-3.8.11-nfc-names.patch puts in the library; the linker keeps it.
ARCHIVE_MARKER="zivlet-nfc-names-1"
CONTENTS=$APP/Contents
problems=0
problem() { echo "check-bundle: $*" >&2; problems=1; }

[[ -d "$CONTENTS" ]] || { echo "check-bundle: $APP is not an app bundle" >&2; exit 1; }

# Install names a Mach-O loads, without its own id line.
deps_of() { otool -L "$1" | tail -n +2 | awk '{print $1}' | grep -v -x -F "$(otool -D "$1" | tail -n +2)" || true; }

check_deps() {
    local file=$1 dep lib
    for dep in $(deps_of "$file"); do
        case "$dep" in
            /usr/lib/* | /System/Library/*) ;;
            @rpath/*)
                lib=${dep#@rpath/}
                [[ -f "$CONTENTS/Frameworks/$lib" ]] || problem "${file#"$APP/"} needs $lib, missing from Contents/Frameworks"
                ;;
            *) problem "${file#"$APP/"} loads $dep (outside the bundle and the OS)" ;;
        esac
    done
}

for helper in $HELPERS; do
    file=$CONTENTS/Helpers/$helper
    if [[ ! -x "$file" ]]; then problem "Contents/Helpers/$helper is missing"; continue; fi
    check_deps "$file"
    rpaths=$(otool -l "$file" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | tr '\n' ' ')
    [[ "$rpaths" == "$RPATH " ]] || problem "Contents/Helpers/$helper has LC_RPATH [$rpaths] (want $RPATH)"
done
entitlements_of() {
    local found
    found=$(codesign -d --entitlements - --xml "$1" 2>/dev/null)
    [[ -n "$found" ]] || { echo none; return; }
    plutil -convert json -r -o - - <<<"$found" 2>/dev/null | tr -d ' \n' | sed 's#\\/#/#g' || echo unreadable
}
check_entitlements() { # a path in Contents, and what it must have: JSON, or none
    local found; found=$(entitlements_of "$CONTENTS/$1")
    [[ "$found" == "$2" ]] || problem "Contents/$1 has entitlements $found (want $2)"
}
check_grants() {
    local file=$CONTENTS/$GRANTS/Contents/MacOS/ZivletGrants identifier
    if [[ ! -x "$file" ]]; then problem "Contents/$GRANTS is missing"; return; fi
    identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CONTENTS/$GRANTS/Contents/Info.plist" 2>/dev/null || true)
    [[ "$identifier" == "$GRANTS_ID" ]] || problem "Contents/$GRANTS has identifier [$identifier] (want $GRANTS_ID)"
    check_entitlements "$GRANTS" "$GRANTS_ENTITLEMENTS"
    check_deps "$file"
}
check_worker() {
    local bundle=$CONTENTS/$WORKER identifier
    if [[ ! -x "$bundle/Contents/MacOS/ZivletWorker" ]]; then problem "Contents/$WORKER is missing"; return; fi
    identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null || true)
    [[ "$identifier" == "$WORKER_ID" ]] || problem "Contents/$WORKER has identifier [$identifier] (want $WORKER_ID)"
    check_entitlements "$WORKER" "$WORKER_ENTITLEMENTS"
    check_deps "$bundle/Contents/MacOS/ZivletWorker"
    local dep
    for dep in $(deps_of "$bundle/Contents/MacOS/ZivletWorker"); do
        case "$(basename "$dep")" in
            libcrypto* | libssl* | libgnutls* | libtls*)
                problem "Contents/$WORKER/Contents/MacOS/ZivletWorker loads $dep (no OpenSSL or GnuTLS in the worker)" ;;
        esac
    done
}
# Code that reads untrusted files runs in the worker and nowhere else: $1 is text only it has, $2 its name ($3 with its
# article).
check_placement() {
    local worker=$CONTENTS/$WORKER/Contents/MacOS/ZivletWorker file
    if [[ -f "$worker" ]] && ! LC_ALL=C grep -qaF -- "$1" "$worker"; then
        problem "Contents/$WORKER/Contents/MacOS/ZivletWorker has no $2"
    fi
    for file in MacOS/Zivlet "$TOOL" "$GRANTS/Contents/MacOS/ZivletGrants"; do
        if [[ -f "$CONTENTS/$file" ]] && LC_ALL=C grep -qaF -- "$1" "$CONTENTS/$file"; then
            problem "Contents/$file has ${3:-$2} (it belongs only in the worker)"
        fi
    done
}
check_tool() {
    local file=$CONTENTS/$TOOL identifier
    if [[ ! -x "$file" ]]; then problem "Contents/$TOOL is missing"; return; fi
    identifier=$(codesign -dv "$file" 2>&1 | awk -F= '/^Identifier=/ { print $2 }')
    [[ "$identifier" == "$TOOL_ID" ]] ||
        problem "Contents/$TOOL is signed as [$identifier] (want $TOOL_ID, or the worker refuses it)"
    check_entitlements "$TOOL" none
    check_deps "$file"
}
check_finder() {
    local bundle=$CONTENTS/$FINDER identifier ext
    if [[ ! -x "$bundle/Contents/MacOS/ZivletFinder" ]]; then problem "Contents/$FINDER is missing"; return; fi
    identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null || true)
    [[ "$identifier" == "$FINDER_ID" ]] || problem "Contents/$FINDER has identifier [$identifier] (want $FINDER_ID)"
    codesign -d --entitlements - --xml "$bundle" 2>/dev/null | grep -q "com.apple.security.app-sandbox" ||
        problem "Contents/$FINDER is not sandboxed"
    check_deps "$bundle/Contents/MacOS/ZivletFinder"
    for ext in $TEMPLATES; do
        [[ -s "$bundle/Contents/Resources/Blank.$ext" ]] || problem "Contents/$FINDER has no Blank.$ext"
    done
}
check_worker
check_grants
check_finder
check_tool
check_placement "$QPDF_MARKER" "qpdf code"
check_placement "$OFFICE_MARKER" "Office engine" "the Office engine"
check_placement "$ARCHIVE_MARKER" "patched libarchive code" "libarchive code"
libraries=0
for lib in "$CONTENTS"/Frameworks/lib*.dylib; do
    [[ -f "$lib" ]] || continue
    check_deps "$lib"
    libraries=$((libraries + 1))
done
if ((problems)); then exit 1; fi
version=$("$CONTENTS/Helpers/ffmpeg" -hide_banner -version 2>&1 | head -1) ||
    { echo "check-bundle: the bundled ffmpeg does not run: $version" >&2; exit 1; }
echo "Bundle OK: $(wc -w <<<"$HELPERS" | tr -d ' ') helpers, $libraries libraries, 1 worker, 1 grants helper, 1 Finder extension, 1 command-line tool ($version)"

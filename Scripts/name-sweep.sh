#!/usr/bin/env bash
# Every letter of Unicode as a file's name and as a link's target, on a disk image of each kind a Mac can write
# (DiskNamesTests): no two names that a disk takes for one may differ for Zivlet, and no extracted link may lead
# out of its item. A quarter of an hour for each kind; on exFAT and FAT32, which are slow, letters below U+3000 and a tenth
# of the links. Build the tests first. The images are in a temporary folder that is removed.
# Usage: Scripts/name-sweep.sh [kind ...]     (apfs apfs-case hfs exfat fat32; default: all)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/Scripts/env.sh"
BOX=$(mktemp -d "${TMPDIR:-/tmp}/zivlet-name-sweep.XXXXXX")
MOUNTED=""
finish() {
    [[ -z "$MOUNTED" ]] || hdiutil detach "$MOUNTED" -force -quiet || true
    rm -rf "$BOX"
}
trap finish EXIT
[[ $# -gt 0 ]] || set -- apfs apfs-case hfs exfat fat32
status=0
for kind in "$@"; do
    size=all
    case "$kind" in
        apfs) system="APFS" ;;
        apfs-case) system="Case-sensitive APFS" ;;
        hfs) system="HFS+" ;;
        exfat) system="ExFAT" size=small ;;
        fat32) system="MS-DOS FAT32" size=small ;;
        *) echo "error: no such kind: $kind" >&2; exit 2 ;;
    esac
    mkdir "$BOX/$kind"
    hdiutil create -type SPARSE -size 8g -fs "$system" -volname ZIVSWEEP -quiet "$BOX/$kind.sparseimage"
    hdiutil attach "$BOX/$kind.sparseimage" -nobrowse -quiet -mountpoint "$BOX/$kind"
    MOUNTED=$BOX/$kind
    echo "== $system"
    (cd "$KIT" && ZIVLET_NAME_SWEEP=$MOUNTED ZIVLET_NAME_SWEEP_KIND=$size nice swift test --skip-build \
        --filter DiskNamesTests) >"$BOX/log" 2>&1 || status=1
    grep -aE '^(names|links):|^✘|Test run with [1-9]' "$BOX/log" | cut -c1-1500 || true
    hdiutil detach "$MOUNTED" -force -quiet
    MOUNTED=""
    rm "$BOX/$kind.sparseimage"
done
exit "$status"

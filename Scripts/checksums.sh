#!/usr/bin/env bash
# build/release/SHA256SUMS: the SHA-256 of every file of a release, to check with `shasum -a 256 -c SHA256SUMS`. Run it
# when nothing changes the files any more.
# Usage: Scripts/checksums.sh <version>
set -euo pipefail
source "$(dirname "$0")/env.sh"
VERSION=${1:?usage: checksums.sh <version>}
cd "${ZIVLET_RELEASE_DIR:-$REPO_ROOT/build/release}"
# The files that release.yml puts on the release page. There is no release without the first two.
for file in "Zivlet-$VERSION.dmg" "Zivlet-$VERSION.zip"; do
    [[ -f "$file" ]] || { echo "error: no $file in $PWD" >&2; exit 1; }
done
files=("Zivlet-$VERSION.dmg" "Zivlet-$VERSION.zip")
for file in "Zivlet-$VERSION-dSYMs.zip" "zivlet-$VERSION-source.tar.xz" "zivlet-$VERSION.spdx.json" appcast.xml; do
    if [[ -f "$file" ]]; then files+=("$file"); else echo "note: no $file, so it gets no checksum"; fi
done
for file in *.delta; do if [[ -f "$file" ]]; then files+=("$file"); fi; done
shasum -a 256 -- "${files[@]}" >SHA256SUMS
echo "SHA256SUMS: ${#files[@]} files"

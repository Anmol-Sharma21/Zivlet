#!/usr/bin/env bash
# The SOURCES.md of a release names every native library that is rebuilt from the bundle, and the script that does it.
# A small repository without pinned sources and a stand-in for Cargo keep it offline.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo/Scripts" "$T/repo/Vendor/rs/zivlet-svg" "$T/bin"
cp "$ROOT/Scripts/env.sh" "$ROOT/Scripts/source-bundle.sh" "$T/repo/Scripts/"
echo "# nothing pinned" >"$T/repo/Vendor/versions.lock"
printf '#!/bin/sh\nfor last; do :; done\nmkdir -p "$last"\n' >"$T/bin/cargo"
chmod +x "$T/bin/cargo"
git -C "$T/repo" init -q
git -C "$T/repo" add .
git -C "$T/repo" -c user.name=test -c user.email=test@localhost -c commit.gpgsign=false commit -qm test
PATH=$T/bin:$PATH ZIVLET_RELEASE_DIR=$T/release "$T/repo/Scripts/source-bundle.sh" 0.0.0-test >/dev/null
guide=$(tar -xOf "$T/release/zivlet-0.0.0-test-source.tar.xz" zivlet-0.0.0-test-source/SOURCES.md)
for word in CQPDF Vendor/build-qpdf.sh CArchive libarchive liblzma zstd lz4 Vendor/build-archive.sh \
    Vendor/patches/ ZivletWorker; do
    assert_contains "$guide" "$word"
done
echo "PASS test-source-guide"

#!/usr/bin/env bash
# build-archive.sh's CMake lines (printed by --print-config, no build) keep these decisions:
# static, arm64, macOS 26.0, build paths mapped away, nothing from Homebrew; zlib, bzip2 and iconv from the
# SDK; no OpenSSL, mbed TLS, Nettle, lzo2, libb2, XML parser or ACLs; zstd without its legacy formats; no tools or
# tests. --check-patch applies the NFC patch to a scratch copy of the pinned libarchive's archive_string.c (taken from
# the verified tarball; fetched once when missing) and checks that its marker is not inside a struct. Nothing is built.
source "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cfg=$("$ROOT/Vendor/build-archive.sh" --print-config)
line() { grep -E "^$1" <<<"$cfg" || fail "no $1 line in --print-config"; }
common=$(line "common:"); la=$(line "libarchive:"); zstd=$(line "zstd"); xz=$(line "xz:"); lz4=$(line "lz4")

for flag in -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" \
    -DCMAKE_FIND_USE_SYSTEM_ENVIRONMENT_PATH=OFF -mmacosx-version-min=26.0 -ffile-prefix-map=; do
    grep -qF -- "$flag" <<<"$common" || fail "common CMake settings lack $flag"
done
for flag in -DENABLE_OPENSSL=OFF -DENABLE_MBEDTLS=OFF -DENABLE_NETTLE=OFF -DENABLE_LZO=OFF -DENABLE_LIBB2=OFF \
    -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_BSDXML=OFF -DENABLE_ACL=OFF -DENABLE_TEST=OFF \
    -DENABLE_TAR=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_UNZIP=OFF -DENABLE_LZMA=ON -DENABLE_ZSTD=ON \
    -DENABLE_LZ4=ON -DENABLE_BZip2=ON -DENABLE_ZLIB=ON -DENABLE_ICONV=ON /usr/lib/libz.tbd /usr/lib/libbz2.tbd \
    /usr/lib/libiconv.tbd /lib/liblzma.a /lib/libzstd.a /lib/liblz4.a; do
    grep -qF -- "$flag" <<<"$la" || fail "libarchive's CMake line lacks $flag"
done
for flag in -DZSTD_LEGACY_SUPPORT=OFF -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_SHARED=OFF; do
    grep -qF -- "$flag" <<<"$zstd" || fail "zstd's CMake line lacks $flag"
done
for flag in -DXZ_TOOL_XZ=OFF -DXZ_NLS=OFF -DXZ_DOC=OFF; do
    grep -qF -- "$flag" <<<"$xz" || fail "xz's CMake line lacks $flag"
done
grep -qF -- -DLZ4_BUILD_CLI=OFF <<<"$lz4" || fail "lz4's CMake line builds its tool"
if grep -qE -- '/opt/homebrew/(lib|include)|ENABLE_OPENSSL=ON|ENABLE_LZO=ON' <<<"$cfg"; then
    fail "the configuration reaches Homebrew or enables a dependency that must stay out"
fi
assert_contains "$(line "patch:")" "Vendor/patches/libarchive-3.8.11-nfc-names.patch"
assert_file "$ROOT/Vendor/patches/libarchive-3.8.11-nfc-names.patch"
grep -q '^SPDX-License-Identifier: BSD-2-Clause' "$ROOT/Vendor/patches/libarchive-3.8.11-nfc-names.patch" ||
    fail "the patch has no SPDX note"

out=$("$ROOT/Vendor/build-archive.sh" --check-patch 2>&1) || fail "the NFC patch does not apply: $out"
assert_contains "$out" "patch: applies to libarchive 3.8.11"
assert_fails "$ROOT/Vendor/build-archive.sh" --not-an-option
echo "PASS test-build-archive-args"

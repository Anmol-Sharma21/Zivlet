#!/usr/bin/env bash
# Builds CArchive.xcframework for EngineArchive: libarchive 3.8.11 with the NFC
# patch, and the three compression libraries the macOS SDK lacks, all static, arm64, macOS 26.0, linked only into
# ZivletWorker. From the SDK: zlib (gzip, Deflate, zisofs, MSZIP), bzip2, iconv, and CommonCrypto (AES-CTR,
# HMAC-SHA1, PBKDF2 for WinZip AES; digests), which is part of libSystem. Vendored: xz 5.8.4 (liblzma: xz, lzma,
# lzip, 7z LZMA/LZMA2), zstd 1.5.7 (no legacy formats) and lz4 1.10.0. Not built: OpenSSL, mbed TLS, Nettle, lzo2,
# libb2, libxml2, expat (no XAR), ACLs, and libarchive's own tools and tests.
# Usage: Vendor/build-archive.sh [--print-config | --check-patch]
#   (none)          build once; log in Vendor/logs/archive-build-<date>.log with the load average
#   --print-config  print the CMake lines of the four builds and the patch file, build nothing
#   --check-patch   apply the NFC patch to a scratch copy of the pinned libarchive source, build nothing
# Sources come from Vendor/fetch.sh (SHA-256 pinned in Vendor/versions.lock, signatures in signatures.lock); this
# script never downloads by itself and never changes Vendor/src: libarchive is copied, then patched. Build paths are
# mapped away with -ffile-prefix-map; ZIVLET_VENDOR_WORK moves the work tree, ZIVLET_VERSIONS_LOCK the pins (tests);
# ZIVLET_BUILD_JOBS (default 4) caps the parallel jobs, as the Mac is shared.
set -euo pipefail
source "$(dirname "$0")/../Scripts/env.sh" # DEVELOPER_DIR: the same Xcode for every build and key
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${ZIVLET_VENDOR_WORK:-$ROOT/Vendor}
OUT=$WORK/out; STAGING=$WORK/build/archive
JOBS=${ZIVLET_BUILD_JOBS:-4}
ARCHIVE_SOURCES=(xz zstd lz4 libarchive)
PATCH=$ROOT/Vendor/patches/libarchive-3.8.11-nfc-names.patch
export ZERO_AR_DATE=1
source "$ROOT/Vendor/xcframework.sh"

LOCK=${ZIVLET_VERSIONS_LOCK:-$ROOT/Vendor/versions.lock}

# The pinned version of one source, or an error naming the missing pin.
pinned_version() {
    local version
    version=$(awk -v n="$1" '$1 == n { print $2; exit }' "$LOCK")
    [[ -n "$version" ]] || { echo "error: $1 is not pinned in Vendor/versions.lock" >&2; return 1; }
    echo "$version"
}

# The extracted source of one pin, fetched (download + SHA-256) when it is not there yet.
archive_source() {
    local version dir
    version=$(pinned_version "$1") || return 1
    dir=$WORK/src/$1-$version
    if [[ ! -f "$dir/.zivlet-sha256" ]]; then
        "$ROOT/Vendor/fetch.sh" --lock "$LOCK" --downloads "$WORK/downloads" --only "$1" --src "$WORK/src" \
            >/dev/null || return 1
    fi
    echo "$dir"
}

compile_flags() {
    local bld=$1 prefix=$2
    echo "-arch arm64 -mmacosx-version-min=26.0 -O2 -ffile-prefix-map=$WORK/src=/zivlet/src" \
        "-ffile-prefix-map=$bld=/zivlet/build -ffile-prefix-map=$prefix=/zivlet/prefix"
}

# CMake settings shared by the four builds: Ninja, Release, arm64, 26.0, the SDK's clang, nothing from Homebrew.
common_args() {
    local sdk=$1 bld=$2 prefix=$3 flags
    flags=$(compile_flags "$bld" "$prefix")
    printf '%s\n' -G Ninja "-DCMAKE_MAKE_PROGRAM=$(command -v ninja || echo ninja)" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 "-DCMAKE_OSX_SYSROOT=$sdk" \
        "-DCMAKE_C_COMPILER=$(xcrun -f clang)" "-DCMAKE_INSTALL_PREFIX=$prefix" "-DCMAKE_PREFIX_PATH=$prefix" \
        "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" -DCMAKE_FIND_USE_SYSTEM_ENVIRONMENT_PATH=OFF \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_LIBDIR=lib \
        "-DCMAKE_C_FLAGS=$flags"
}

xz_args() {
    printf '%s\n' -DXZ_TOOL_XZ=OFF -DXZ_TOOL_XZDEC=OFF -DXZ_TOOL_LZMADEC=OFF -DXZ_TOOL_LZMAINFO=OFF \
        -DXZ_TOOL_SCRIPTS=OFF -DXZ_DOC=OFF -DXZ_NLS=OFF -DXZ_THREADS=posix -DXZ_MICROLZMA_ENCODER=OFF \
        -DXZ_MICROLZMA_DECODER=OFF
}

zstd_args() {
    printf '%s\n' -DZSTD_BUILD_STATIC=ON -DZSTD_BUILD_SHARED=OFF -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_TESTS=OFF \
        -DZSTD_BUILD_CONTRIB=OFF -DZSTD_BUILD_DICTBUILDER=OFF -DZSTD_LEGACY_SUPPORT=OFF -DZSTD_MULTITHREAD_SUPPORT=ON
}

lz4_args() {
    printf '%s\n' -DLZ4_BUILD_CLI=OFF -DLZ4_BUILD_LEGACY_LZ4C=OFF -DBUILD_STATIC_LIBS=ON \
        -DLZ4_POSITION_INDEPENDENT_LIB=ON
}

# libarchive: the SDK's zlib, bzip2 and iconv; the vendored liblzma, zstd and lz4; CommonCrypto (libSystem) only.
libarchive_args() {
    local sdk=$1 prefix=$2
    printf '%s\n' -DENABLE_OPENSSL=OFF -DENABLE_MBEDTLS=OFF -DENABLE_NETTLE=OFF -DENABLE_CNG=OFF -DENABLE_MD=OFF \
        -DENABLE_LZO=OFF -DENABLE_LIBB2=OFF -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_BSDXML=OFF \
        -DENABLE_WIN32_XMLLITE=OFF -DENABLE_PCREPOSIX=OFF -DENABLE_PCRE2POSIX=OFF -DENABLE_LIBGCC=OFF \
        -DENABLE_ACL=OFF -DENABLE_XATTR=ON -DENABLE_ICONV=ON -DENABLE_ZLIB=ON -DENABLE_BZip2=ON -DENABLE_LZMA=ON \
        -DENABLE_ZSTD=ON -DENABLE_LZ4=ON -DENABLE_TAR=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_UNZIP=OFF \
        -DENABLE_TEST=OFF -DENABLE_COVERAGE=OFF -DENABLE_INSTALL=OFF -DENABLE_WERROR=OFF \
        "-DZLIB_INCLUDE_DIR=$sdk/usr/include" "-DZLIB_LIBRARY=$sdk/usr/lib/libz.tbd" \
        "-DBZIP2_INCLUDE_DIR=$sdk/usr/include" "-DBZIP2_LIBRARY_RELEASE=$sdk/usr/lib/libbz2.tbd" \
        "-DICONV_INCLUDE_DIR=$sdk/usr/include" "-DLIBICONV_PATH=$sdk/usr/lib/libiconv.tbd" \
        "-DLIBLZMA_INCLUDE_DIR=$prefix/include" "-DLIBLZMA_LIBRARY=$prefix/lib/liblzma.a" \
        "-DZSTD_INCLUDE_DIR=$prefix/include" "-DZSTD_LIBRARY=$prefix/lib/libzstd.a" \
        "-DLZ4_INCLUDE_DIR=$prefix/include" "-DLZ4_LIBRARY=$prefix/lib/liblz4.a"
}

print_config() {
    local sdk bld=$STAGING/build prefix=$STAGING/prefix
    sdk=$(xcrun --sdk macosx --show-sdk-path)
    echo "common: $(common_args "$sdk" "$bld" "$prefix" | tr '\n' ' ')"
    echo "xz: $(xz_args | tr '\n' ' ')"
    echo "zstd (build/cmake): $(zstd_args | tr '\n' ' ')"
    echo "lz4 (build/cmake): $(lz4_args | tr '\n' ' ')"
    echo "libarchive: $(libarchive_args "$sdk" "$prefix" | tr '\n' ' ')"
    echo "patch: ${PATCH#"$ROOT"/}"
    echo "jobs: $JOBS"
}

# The marker is a definition of its own, so every brace before it must be closed. A patch can apply and still put it
# in the middle of a struct, which only the build would notice.
marker_is_at_file_scope() {
    awk '/zivlet_nfc_names_patch\[\]/ { found = 1; exit }
        { depth += gsub(/{/, "") - gsub(/}/, "") }
        END { exit !(found && depth == 0) }' "$1"
}

# The pinned libarchive's archive_string.c alone, extracted to a scratch folder, takes the patch cleanly.
check_patch() {
    local version tarball scratch want
    version=$(pinned_version libarchive)
    tarball=$WORK/downloads/libarchive-$version/libarchive-$version.tar.xz
    [[ -f "$tarball" ]] || "$ROOT/Vendor/fetch.sh" --lock "$LOCK" --downloads "$WORK/downloads" --only libarchive \
        --src "$WORK/src" >/dev/null
    want=$(awk '$1 == "libarchive" { sub(/^sha256:/, "", $4); print $4; exit }' "$LOCK")
    [[ "$(shasum -a 256 "$tarball" | cut -d' ' -f1)" == "$want" ]] ||
        { echo "error: $tarball does not match its pinned SHA-256" >&2; return 1; }
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/zivlet-archive-patch.XXXXXX")
    local applies=0 placed=0 source=$scratch/libarchive/archive_string.c
    tar -xf "$tarball" -C "$scratch" --strip-components 1 "libarchive-$version/libarchive/archive_string.c" &&
        (cd "$scratch" && patch -p1 --quiet <"$PATCH" >/dev/null) && applies=1
    ((applies)) && marker_is_at_file_scope "$source" && placed=1
    rm -rf "$scratch" # only the folder made above
    if ((applies && !placed)); then
        echo "error: ${PATCH##*/} puts its marker inside a declaration, so libarchive would not compile" >&2
        return 1
    elif ((applies)); then
        echo "patch: applies to libarchive $version"
    else
        echo "error: ${PATCH##*/} does not apply to libarchive $version" >&2
        return 1
    fi
}

# configure + build + install of one CMake project; every step's output goes to the log.
cmake_project() {
    local name=$1 src=$2 bld=$3 log=$4; shift 4
    cmake -S "$src" -B "$bld/$name" "$@" >>"$log" 2>&1 || return 1
    cmake --build "$bld/$name" --parallel "$JOBS" >>"$log" 2>&1 || return 1
    cmake --install "$bld/$name" >>"$log" 2>&1 || return 1
}

# The three compression libraries into <prefix>, then the patched libarchive's static library in <bld>/libarchive.
# Steps are chained with || return because set -e does not apply inside a function called from an || list.
build_archive_libraries() {
    local sdk=$1 bld=$2 prefix=$3 log=$4 xz zstd lz4 la copy line
    xz=$(archive_source xz) || return 1
    zstd=$(archive_source zstd) || return 1
    lz4=$(archive_source lz4) || return 1
    la=$(archive_source libarchive) || return 1
    local -a common
    while IFS= read -r line; do common+=("$line"); done < <(common_args "$sdk" "$bld" "$prefix")
    cmake_project xz "$xz" "$bld" "$log" "${common[@]}" $(xz_args) || return 1
    cmake_project zstd "$zstd/build/cmake" "$bld" "$log" "${common[@]}" $(zstd_args) || return 1
    cmake_project lz4 "$lz4/build/cmake" "$bld" "$log" "${common[@]}" $(lz4_args) || return 1
    copy=$bld/libarchive-src
    cp -R "$la" "$copy" || return 1
    (cd "$copy" && patch -p1 --quiet <"$PATCH") >>"$log" 2>&1 || return 1
    local -a la_args
    while IFS= read -r line; do la_args+=("$line"); done < <(libarchive_args "$sdk" "$prefix")
    cmake -S "$copy" -B "$bld/libarchive" "${common[@]}" "${la_args[@]}" >>"$log" 2>&1 || return 1
    cmake --build "$bld/libarchive" --target archive_static --parallel "$JOBS" >>"$log" 2>&1 || return 1
}

# libarchive + liblzma + libzstd + liblz4 -> libCArchive.a, with archive.h, archive_entry.h and a module map.
package_archive() {
    local bld=$1 prefix=$2 dir=$STAGING/CArchive copy=$1/libarchive-src lib
    lib=$(find "$bld/libarchive" -name 'libarchive.a' | head -1)
    [[ -f "$lib" ]] || { echo "error: no libarchive.a in $bld/libarchive" >&2; return 1; }
    rm -rf "$dir"; mkdir -p "$dir/Headers/CArchive"
    xcrun libtool -static -o "$dir/libCArchive.a" "$lib" "$prefix/lib/liblzma.a" "$prefix/lib/libzstd.a" \
        "$prefix/lib/liblz4.a"
    cp "$copy/libarchive/archive.h" "$copy/libarchive/archive_entry.h" "$dir/Headers/CArchive/"
    cat >"$dir/Headers/CArchive/module.modulemap" <<'MAP'
module CArchive {
    header "archive.h"
    header "archive_entry.h"
    link "CArchive"
    link "z"
    link "bz2"
    link "iconv"
    export *
}
MAP
    package_xcframework CArchive "$dir/libCArchive.a" "$dir/Headers"
}

build_archive() {
    local sdk bld=$STAGING/build prefix=$STAGING/prefix log start
    sdk=$(xcrun --sdk macosx --show-sdk-path)
    command -v ninja >/dev/null || { echo "error: ninja not found (brew install ninja)" >&2; return 1; }
    mkdir -p "$WORK/logs"; log=$WORK/logs/archive-build-$(date +%Y%m%d-%H%M%S).log
    local pins_re="^($(IFS='|'; echo "${ARCHIVE_SOURCES[*]}"))[[:space:]]"
    SOURCE_DATE_EPOCH=$(git -C "$ROOT" log -1 --format=%ct -G"$pins_re" -- Vendor/versions.lock 2>/dev/null || true)
    export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1761004800}
    export PKG_CONFIG_LIBDIR=$prefix/lib/pkgconfig PKG_CONFIG_PATH=
    echo "start $(date -u +%FT%TZ), load average $(sysctl -n vm.loadavg), jobs $JOBS" >"$log"
    start=$SECONDS
    rm -rf "$bld" "$prefix"; mkdir -p "$bld" "$prefix"
    build_archive_libraries "$sdk" "$bld" "$prefix" "$log" ||
        { echo "error: the archive build failed; see $log" >&2; return 1; }
    package_archive "$bld" "$prefix"
    echo "done in $((SECONDS - start)) s, load average $(sysctl -n vm.loadavg)" >>"$log"
}

case "${1:-}" in
    --print-config) print_config ;;
    --check-patch) check_patch ;;
    "") build_archive ;;
    *) echo "usage: build-archive.sh [--print-config | --check-patch]" >&2; exit 2 ;;
esac

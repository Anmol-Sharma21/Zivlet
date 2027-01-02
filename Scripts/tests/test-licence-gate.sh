#!/usr/bin/env bash
# licence-gate.sh matches Vendor/licenses.json to Vendor/versions.lock, allows only listed licences, needs every
# licence file and refuses a nonfree ffmpeg; collect-licences.sh and source-bundle.sh produce what ships.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
gate() { "$ROOT/Scripts/licence-gate.sh" --lock "$T/versions.lock" --manifest "$T/licenses.json" "$@" 2>&1; }
reset() { cp "$ROOT/Vendor/versions.lock" "$ROOT/Vendor/licenses.json" "$T/"; }

reset
out=$(gate) || fail "the real lock and manifest must pass: $out"
assert_contains "$out" "Licences OK: 19 components"
# qpdf's MD5 code is under RSA's MD5 notice, which is accepted: nothing
# waits for a decision, and a release passes.
[[ "$out" != *"not accepted yet"* ]] || fail "no licence should wait for a decision: $out"
release=$(gate --release) || fail "a release must pass the gate: $release"
grep -q 'licence-gate.sh" --release' "$ROOT/Scripts/release-local.sh" || fail "the release does not run the gate with --release"

# A licence that asks for words in the product's documentation (IJG, RSA-MD) needs its acknowledgement.
reset; jq 'del(.components[] | select(.name == "libjpeg-turbo") | .acknowledgement)' \
    "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "no acknowledgement for libjpeg-turbo"
assert_fails gate

reset; jq 'del(.components[] | select(.name == "zimg"))' "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "no licence entry for zimg"
assert_fails gate

reset; jq 'del(.components[] | select(.name == "qpdf"))' "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "no licence entry for qpdf"
assert_fails gate

# CArchive's four libraries. liblzma's 0BSD is allowed; an id that only starts like it is not.
for name in libarchive xz zstd lz4; do
    reset; jq --arg n "$name" 'del(.components[] | select(.name == $n))' "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
    assert_contains "$(gate || true)" "no licence entry for $name"
    assert_fails gate
done
reset; jq '(.components[] | select(.name == "opus") | .spdx) = "0BSD"' "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
out=$(gate) || fail "0BSD must be allowed: $out"
reset; jq '(.components[] | select(.name == "opus") | .spdx) = "0BSD-Modified"' \
    "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "licence not allowed: opus (0BSD-Modified)"
assert_fails gate

reset; jq '(.components[] | select(.name == "lame") | .spdx) = "LicenseRef-Proprietary"' \
    "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "licence not allowed"
assert_fails gate

reset; jq '(.components[] | select(.name == "opus") | .files) = ["NO-SUCH-FILE"]' \
    "$ROOT/Vendor/licenses.json" > "$T/licenses.json"
assert_contains "$(gate || true)" "NO-SUCH-FILE"

reset; printf '#!/bin/sh\necho "  configuration: --enable-gpl --enable-nonfree"\n' > "$T/ffmpeg"; chmod +x "$T/ffmpeg"
assert_contains "$(gate --ffmpeg "$T/ffmpeg" || true)" "nonfree"
assert_fails gate --ffmpeg "$T/ffmpeg"

# Licence texts collected for Contents/Resources/Licenses.
LICENSES_OUT=$T/licenses "$ROOT/Scripts/collect-licences.sh" >/dev/null
for name in ffmpeg x264 svtav1 libwebp resvg qpdf libjpeg-turbo rust-crates; do assert_file "$T/licenses/$name.txt"; done
# qpdf's Apache NOTICE is reproduced verbatim; libjpeg-turbo carries the IJG README it requires.
notice=$(tar -xOf "$ROOT/Vendor/downloads/qpdf-12.4.2/qpdf-12.4.2.tar.gz" qpdf-12.4.2/NOTICE.md)
grep -qF -- "$(head -1 <<<"$notice")" "$T/licenses/qpdf.txt" || fail "qpdf.txt lacks NOTICE.md"
[[ "$(awk '/^===== NOTICE.md =====$/ { on = 1; getline; next } on && /^===== / { exit } on' "$T/licenses/qpdf.txt")" == \
    "$notice" ]] || fail "qpdf.txt does not reproduce NOTICE.md verbatim"
grep -q "Apache License" "$T/licenses/qpdf.txt" || fail "qpdf.txt lacks the Apache licence"
grep -q "Independent JPEG Group" "$T/licenses/libjpeg-turbo.txt" || fail "libjpeg-turbo.txt lacks README.ijg"
# The binary's documentation states the IJG sentence (README.ijg clause 2) and names qpdf's MD5 code as RSA's notice
# asks; qpdf.txt keeps that notice.
ijg="This software is based in part on the work of the Independent JPEG Group."
rsa="derived from the RSA Data Security, Inc. MD5 Message-Digest Algorithm"
grep -qF "$ijg" "$T/licenses/index.html" || fail "index.html lacks the IJG acknowledgement"
grep -qF "$rsa" "$T/licenses/index.html" || fail "index.html lacks the RSA MD5 identification"
grep -qF "$ijg" "$ROOT/THIRD_PARTY_NOTICES.md" || fail "THIRD_PARTY_NOTICES.md lacks the IJG acknowledgement"
grep -qF "$rsa" "$ROOT/THIRD_PARTY_NOTICES.md" || fail "THIRD_PARTY_NOTICES.md lacks the RSA MD5 identification"
grep -qF "Copyright (C) 1991-2, RSA Data Security, Inc." "$T/licenses/qpdf.txt" || fail "qpdf.txt lacks RSA's MD5 notice"
grep -qF "These notices must be retained" "$T/licenses/qpdf.txt" || fail "qpdf.txt cuts RSA's MD5 notice short"
# CArchive's licence texts are the upstream files, word for word; lz4's is the library's, not the GPL tools'.
verbatim() {
    local name=$1 version=$2 file=$3
    diff <(awk -v mark="===== $file =====" '$0 == mark { on = 1; getline; next } on && /^===== / { exit } on' \
        "$T/licenses/$name.txt" | sed -e '$ { /^$/d; }') <(cat "$ROOT/Vendor/src/$name-$version/$file") >/dev/null ||
        fail "$name.txt does not reproduce $file verbatim"
}
verbatim libarchive 3.8.11 COPYING
verbatim xz 5.8.4 COPYING; verbatim xz 5.8.4 COPYING.0BSD
verbatim zstd 1.5.7 LICENSE
verbatim lz4 1.10.0 lib/LICENSE
# COPYING does not repeat the three-clause notice of the files that carry one, so those come from the sources.
for words in "The Regents of the University of California" "Neither the name of the University" \
    "archive_umask.c (its notice)"; do
    grep -qF -- "$words" "$T/licenses/libarchive.txt" || fail "libarchive.txt lacks: $words"
done
# A notice can sit in the middle of a file, and holders are often named only in file headers. So the sources are
# searched: each three-clause file is listed, each wording of the disclaimer is there, and so is each holder.
library_sources() {
    find "$ROOT/Vendor/src/$1" \( -name '*.c' -o -name '*.h' -o -name '*.S' \) ! -name '*windows*' \
        ! -path '*/legacy/*' ! -path '*/deprecated/*' ! -path '*/dictBuilder/*' ! -path '*/dll/*' ! -path '*/example/*' \
        ! -path '*/test/*'
}
# Without the quotation marks, which one header mistypes.
squeeze() { tr -d "\`'" | tr -s '[:space:]*' ' ' | sed 's/ $//; s/^ //'; }
for entry in "libarchive libarchive-3.8.11/libarchive" "xz xz-5.8.4/src/liblzma" "xz xz-5.8.4/src/common" \
    "zstd zstd-1.5.7/lib" "lz4 lz4-1.10.0/lib"; do
    name=${entry%% *}; dir=${entry#* }; shipped=$(squeeze <"$T/licenses/$name.txt")
    files=$(library_sources "$dir"); [[ -n "$files" ]] || fail "no sources in $dir"
    while IFS= read -r file; do
        [[ "$shipped" == *"$(basename "$file") (its notice)"* ]] || fail "$name.txt lacks the three-clause notice of $file"
    done < <(xargs grep -lE 'Neither the name of' <<<"$files" | grep -v 'umask_private.h' || true)
    while IFS= read -r words; do
        words=$(squeeze <<<"$words")
        [[ "$shipped" == *"$words"* ]] || fail "$name.txt lacks a notice of $dir: $words"
    done < <(xargs grep -hoE 'SOFTWARE IS PROVIDED BY .*|Copyright .*[0-9©)].*[A-Za-z].*' <<<"$files" | sort -u)
done
grep -qF "Tino Reichardt" "$T/licenses/zstd.txt" || fail "zstd.txt lacks the notice of its threading code"
for words in "four files, among them archive_entry.c, also carry" "The NetBSD Foundation, Thomas Moestl and Yann Collet" \
    "| libarchive | 3.8.11 |" "| xz (liblzma only) | 5.8.4 | 0BSD |" "| zstd | 1.5.7 |" "| lz4 | 1.10.0 |" \
    "Zivlet patches libarchive so names are stored in Unicode NFC" \
    "Vendor/patches/libarchive-3.8.11-nfc-names.patch"; do
    grep -qF -- "$words" "$ROOT/THIRD_PARTY_NOTICES.md" || fail "THIRD_PARTY_NOTICES.md lacks: $words"
done
grep -q "GNU GENERAL PUBLIC LICENSE" "$T/licenses/ffmpeg.txt" || fail "ffmpeg.txt lacks the GPL text"
grep -q "tiny-skia" "$T/licenses/rust-crates.txt" || fail "crate licences lack tiny-skia"
grep -q 'href="zimg.txt"' "$T/licenses/index.html" || fail "index.html lacks zimg"

# Corresponding source: the repository, every pinned tarball, the crates and a rebuild guide.
ZIVLET_RELEASE_DIR=$T/release "$ROOT/Scripts/source-bundle.sh" 0.0.0-test >/dev/null
listing=$(tar -tf "$T/release/zivlet-0.0.0-test-source.tar.xz")
for entry in ffmpeg-9.0.2.tar.xz "x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2" Vendor/build-media.sh \
    qpdf-12.4.2.tar.gz libjpeg-turbo-3.2.0.tar.gz Vendor/build-qpdf.sh Vendor/rs/zivlet-svg/Cargo.lock \
    libarchive-3.8.11.tar.xz xz-5.8.4.tar.xz zstd-1.5.7.tar.gz lz4-1.10.0.tar.gz Vendor/build-archive.sh \
    Vendor/patches/libarchive-3.8.11-nfc-names.patch vendor/resvg-0.47.0/ SOURCES.md; do
    grep -qF -- "$entry" <<<"$listing" || fail "source bundle lacks $entry"
done
guide=$(tar -xOf "$T/release/zivlet-0.0.0-test-source.tar.xz" zivlet-0.0.0-test-source/SOURCES.md)
for word in qpdf libjpeg-turbo CQPDF libarchive CArchive ZivletWorker; do
    grep -qF -- "$word" <<<"$guide" || fail "SOURCES.md does not name $word"
done
echo "PASS test-licence-gate"

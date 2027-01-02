#!/usr/bin/env bash
# cache-key.sh hashes exactly the vendor build inputs; unpack.sh refuses an archive built from other inputs.
source "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
key() { "$ROOT/Vendor/cache-key.sh" --root "$T/repo" "$@"; }
mkdir -p "$T/repo"
(cd "$ROOT" && git ls-files Vendor Scripts/env.sh Scripts/ci-vendor.sh | tar -cf - -T -) | tar -xf - -C "$T/repo"

base=$(key)
[[ "$base" =~ ^[0-9a-f]{64}$ ]] || fail "key is not 64 hex chars: $base"
for c in media CWebP CZivletSVG CQPDF CArchive; do [[ "$(key "$c")" =~ ^[0-9a-f]{64}$ ]] || fail "no key for $c"; done
assert_fails "$ROOT/Vendor/cache-key.sh" --root "$T/repo" nonsense

# Unrelated files do not change any key.
media=$(key media); svg=$(key CZivletSVG)
echo "notes" > "$T/repo/Vendor/NOTES.txt"; echo "# more" >> "$T/repo/Vendor/tests/test-fetch.sh"
assert_eq "$(key)" "$base" "after an unrelated change"

# A pin for a source that media and CWebP do not build changes neither key; their own pins do.
media=$(key media); webp=$(key CWebP); pdf=$(key CQPDF)
echo "other 1.0 https://example.invalid/other-1.0.tar.gz sha256:$(printf '0%.0s' {1..64})" >>"$T/repo/Vendor/versions.lock"
assert_eq "$(key media)" "$media" "a pin media does not build changed its key"
assert_eq "$(key CWebP)" "$webp" "a pin CWebP does not build changed its key"
sed -i '' 's/^zimg  /zimg x/' "$T/repo/Vendor/versions.lock"
[[ "$(key media)" != "$media" ]] || fail "the zimg pin is not in the media key"
assert_eq "$(key CWebP)" "$webp" "the CWebP key must not depend on the zimg pin"
sed -i '' 's/^libwebp  /libwebp x/' "$T/repo/Vendor/versions.lock"
[[ "$(key CWebP)" != "$webp" ]] || fail "the libwebp pin is not in the CWebP key"
assert_eq "$(key CQPDF)" "$pdf" "a media pin changed the CQPDF key"
# CQPDF hashes only the qpdf and libjpeg-turbo pins and its own build scripts.
pdf=$(key CQPDF); all=$(key); webp=$(key CWebP)
sed -i '' 's/^qpdf  /qpdf x/' "$T/repo/Vendor/versions.lock"
[[ "$(key CQPDF)" != "$pdf" ]] || fail "the qpdf pin is not in the CQPDF key"
[[ "$(key)" != "$all" ]] || fail "the CQPDF key is not part of the whole key"
assert_eq "$(key CWebP)" "$webp" "the CWebP key must not depend on the qpdf pin"
pdf=$(key CQPDF); sed -i '' 's/^libjpeg-turbo /libjpeg-turbo x/' "$T/repo/Vendor/versions.lock"
[[ "$(key CQPDF)" != "$pdf" ]] || fail "the libjpeg-turbo pin is not in the CQPDF key"
pdf=$(key CQPDF); svg=$(key CZivletSVG); echo "# x" >>"$T/repo/Vendor/build-qpdf.sh"
[[ "$(key CQPDF)" != "$pdf" ]] || fail "build-qpdf.sh is not in the CQPDF key"
assert_eq "$(key CZivletSVG)" "$svg" "the SVG key must not depend on build-qpdf.sh"
pdf=$(key CQPDF); echo "# x" >>"$T/repo/Vendor/verify-native.sh"
[[ "$(key CQPDF)" != "$pdf" ]] || fail "verify-native.sh is not in the CQPDF key"
# CArchive hashes its four pins, its build and gate, and the NFC patch.
archive=$(key CArchive); pdf=$(key CQPDF); all=$(key)
echo "# x" >>"$T/repo/Vendor/patches/libarchive-3.8.11-nfc-names.patch"
[[ "$(key CArchive)" != "$archive" ]] || fail "the NFC patch is not in the CArchive key"
[[ "$(key)" != "$all" ]] || fail "the CArchive key is not part of the whole key"
assert_eq "$(key CQPDF)" "$pdf" "the CQPDF key must not depend on the NFC patch"
for pin in libarchive xz zstd lz4; do
    archive=$(key CArchive); sed -i '' "s/^$pin  */&x/" "$T/repo/Vendor/versions.lock"
    [[ "$(key CArchive)" != "$archive" ]] || fail "the $pin pin is not in the CArchive key"
done
assert_eq "$(key CQPDF)" "$pdf" "the CQPDF key must not depend on CArchive's pins"
media=$(key media); base=$(key)

# The media key's pins are exactly the sources build-media.sh builds.
built=$(sed -n 's/^ALL=(\(.*\))$/\1/p' "$ROOT/Vendor/build-media.sh" | tr ' ' '\n' | sort | xargs)
keyed=$(sed -n 's/^MEDIA_SOURCES="\(.*\)"$/\1/p' "$ROOT/Vendor/cache-key.sh" | tr ' ' '\n' | sort | xargs)
assert_eq "$keyed" "$built" "media key pins vs build-media.sh ALL"

# One byte in an input changes the keys that depend on it, and only those.
echo "pcm_s24le" >> "$T/repo/Vendor/encoders.txt"
[[ "$(key)" != "$base" ]] || fail "encoders.txt not in the key"
[[ "$(key media)" != "$media" ]] || fail "encoders.txt not in the media key"
assert_eq "$(key CZivletSVG)" "$svg" "the SVG key must not depend on encoders.txt"
echo "// x" >> "$T/repo/Vendor/rs/zivlet-svg/src/lib.rs"
[[ "$(key CZivletSVG)" != "$svg" ]] || fail "crate source not in the SVG key"

# The scripts that drive, verify, pack and restore every output are in every key: a change to one of them cannot
# produce outputs under the key of the code before it.
for script in Vendor/vendor.sh Vendor/verify-media.sh Vendor/check-tools.sh Vendor/fetch.sh Vendor/pack.sh \
    Vendor/unpack.sh Vendor/cache-key.sh Vendor/ensure-media.sh Vendor/ensure-native.sh Scripts/env.sh \
    Scripts/ci-vendor.sh; do
    before=$(key media)/$(key CWebP)/$(key CZivletSVG)/$(key CQPDF)
    echo "# changed" >>"$T/repo/$script"
    after=$(key media)/$(key CWebP)/$(key CZivletSVG)/$(key CQPDF)
    IFS=/ read -r m1 w1 s1 p1 <<<"$before"; IFS=/ read -r m2 w2 s2 p2 <<<"$after"
    [[ "$m1" != "$m2" && "$w1" != "$w2" && "$s1" != "$s2" && "$p1" != "$p2" ]] ||
        fail "$script is not in every component key"
done

# unpack.sh: refuses an archive whose KEY differs from the current inputs unless --force.
mkdir -p "$T/w/out/media-stage/Helpers"; echo stub > "$T/w/out/media-stage/Helpers/ffmpeg"
echo "0000000000000000000000000000000000000000000000000000000000000000" > "$T/w/out/KEY"
ZIVLET_VENDOR_WORK=$T/w "$ROOT/Vendor/pack.sh" >/dev/null
tarball=$(ls "$T"/w/out/zivlet-vendor-*.tar.xz); assert_file "$tarball"
mkdir -p "$T/w2"
assert_fails env ZIVLET_VENDOR_WORK="$T/w2" "$ROOT/Vendor/unpack.sh" "$tarball"
assert_no_file "$T/w2/out/media-stage/Helpers/ffmpeg"
# --force skips the key checks only; the stub stage goes past a stand-in verifier (test-unpack-verify.sh covers
# the real refusals).
printf '#!/usr/bin/env bash\nexit 0\n' >"$T/verify"; chmod +x "$T/verify"
ZIVLET_VERIFY_MEDIA=$T/verify ZIVLET_VENDOR_WORK=$T/w2 "$ROOT/Vendor/unpack.sh" "$tarball" --force >/dev/null
assert_eq "$(cat "$T/w2/out/media-stage/Helpers/ffmpeg")" "stub"
# An archive with a member outside out/ is refused.
mkdir -p "$T/evil/x"; echo bad > "$T/evil/x/f"; tar -C "$T/evil" -cJf "$T/evil.tar.xz" x
assert_fails env ZIVLET_VENDOR_WORK="$T/w2" "$ROOT/Vendor/unpack.sh" "$T/evil.tar.xz" --force
echo "PASS test-cache-key"

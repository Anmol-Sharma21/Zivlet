#!/usr/bin/env bash
# Gate for the static archive engine library. Fails on: a slice other than arm64; an
# object whose LC_BUILD_VERSION minos is not 26.0 (or that has none); a reference to OpenSSL, mbed TLS, Nettle or
# GnuTLS; no reference to CommonCrypto's AES, PBKDF2 or HMAC (WinZip AES needs all three); a missing libarchive,
# liblzma, zstd or lz4 entry point; lzo2 or an XML parser built in; no NFC patch marker; a build machine's path.
# Prints one line per problem.
# Usage: Vendor/verify-archive.sh CArchive | --archive <lib.a>
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${ZIVLET_VENDOR_WORK:-$ROOT/Vendor}
MACOS_MIN=26.0
EXTERNAL_CRYPTO='^_(EVP|SSL|OPENSSL|ERR|RAND|BIO|CRYPTO)_|^_gnutls_|^_mbedtls_|^_nettle_'
ZSTD_OWN=_ERR_getErrorString # zstd's error_private.c, not OpenSSL; allowed only when the archive defines it
COMMON_CRYPTO=(_CCCryptorCreateWithMode _CCKeyDerivationPBKDF _CCHmacInit)
ENTRY_POINTS=(_archive_write_set_passphrase _archive_read_add_passphrase _archive_read_support_format_rar5
    _archive_read_support_format_7zip _archive_write_set_format_zip _lzma_stream_decoder _ZSTD_decompressStream
    _LZ4F_decompress)
NOT_BUILT='^_(lzo1x_|__lzo_|xmlTextReader|xmlReader|XML_ParserCreate)'
PATCH_MARKER=zivlet-nfc-names-1
LEAK_PATTERN='/Users/|/private/tmp|/var/folders/|/opt/homebrew'

case "${1:-}" in
    CArchive) ARCHIVE=$(find "$WORK/out/CArchive.xcframework" -name libCArchive.a 2>/dev/null | head -1) ;;
    --archive) ARCHIVE=${2:-} ;;
    *) echo "usage: verify-archive.sh CArchive | --archive <lib.a>" >&2; exit 2 ;;
esac
[[ -n "${ARCHIVE:-}" && -f "$ARCHIVE" ]] || { echo "verify-archive: no archive for ${2:-$1}" >&2; exit 1; }
name=$(basename "$ARCHIVE")
problems=0
problem() { echo "verify-archive: $name: $*" >&2; problems=1; }

archs=$(lipo -archs "$ARCHIVE" 2>/dev/null || true)
[[ "$archs" == arm64 ]] || problem "not arm64 only (slices: ${archs:-none})"

# One minos per object: LC_BUILD_VERSION's minos, or "none" for an object that lacks the command.
minos=$(otool -l "$ARCHIVE" | awk '
    /^.*\(.*\.o\):$/ { if (member != "") print (found ? found : "none"); member = $0; found = "" }
    /cmd LC_BUILD_VERSION/ { want = 1 }
    want && $1 == "minos" { found = $2; want = 0 }
    END { if (member != "") print (found ? found : "none") }' | sort -u)
for value in $minos; do
    [[ "$value" == "$MACOS_MIN" ]] || problem "an object has minos $value (want $MACOS_MIN)"
done

# Whole listings first: grep -q stops at its first match, and under pipefail a cut-off nm fails the check.
undefined=$(nm -u "$ARCHIVE" 2>/dev/null | sort -u || true)
defined=$(nm -gU "$ARCHIVE" 2>/dev/null | awk '{ print $NF }' | sort -u || true)
own=$(grep -xF "$ZSTD_OWN" <<<"$defined" || true)
external=$(grep -E "$EXTERNAL_CRYPTO" <<<"$undefined" | grep -vxF "${own:-none}" | tr '\n' ' ' || true)
[[ -z "$external" ]] || problem "references an external crypto library: $external"
for symbol in "${COMMON_CRYPTO[@]}"; do
    grep -qx -- "$symbol" <<<"$undefined" || problem "does not use CommonCrypto's $symbol"
done
for symbol in "${ENTRY_POINTS[@]}"; do
    grep -qx -- "$symbol" <<<"$defined" || problem "lacks $symbol"
done
built=$(grep -E "$NOT_BUILT" <<<"$undefined"$'\n'"$defined" | sort -u | tr '\n' ' ' || true)
[[ -z "$built" ]] || problem "has code that must stay out (lzo2 or an XML parser): $built"

strings_out=$(strings -a "$ARCHIVE")
grep -qF -- "$PATCH_MARKER" <<<"$strings_out" || problem "has no NFC patch marker ($PATCH_MARKER)"
leaks=$(grep -E "$LEAK_PATTERN" <<<"$strings_out" | head -3 | tr '\n' ' ' || true)
[[ -z "$leaks" ]] || problem "contains a build path: $leaks"

((problems == 0)) || exit 1
echo "$name: arm64, minos $MACOS_MIN, CommonCrypto only, NFC patch, no build paths"

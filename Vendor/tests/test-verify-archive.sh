#!/usr/bin/env bash
# verify-archive.sh refuses a static archive with a slice other than arm64, an object built for another macOS than
# 26.0, a reference to OpenSSL, no use of CommonCrypto, a missing entry point, lzo2 code, no NFC patch marker, or a
# build machine's path; a clean archive passes. The archives are made here from our own tiny C files: they only
# name the symbols the gate looks for, nothing of libarchive is built.
source "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

cat >"$T/entry.c" <<'C'
int archive_write_set_passphrase(void) { return 0; }
int archive_read_add_passphrase(void) { return 0; }
int archive_read_support_format_rar5(void) { return 0; }
int archive_read_support_format_7zip(void) { return 0; }
int archive_write_set_format_zip(void) { return 0; }
int lzma_stream_decoder(void) { return 0; }
int ZSTD_decompressStream(void) { return 0; }
int LZ4F_decompress(void) { return 0; }
C
cat >"$T/crypto.c" <<'C'
extern int CCCryptorCreateWithMode(void), CCKeyDerivationPBKDF(void), CCHmacInit(void);
int uses_common_crypto(void) { return CCCryptorCreateWithMode() + CCKeyDerivationPBKDF() + CCHmacInit(); }
C
cat >"$T/aesonly.c" <<'C'
extern int CCCryptorCreateWithMode(void);
int uses_aes_only(void) { return CCCryptorCreateWithMode(); }
C
cat >"$T/marker.c" <<'C'
__attribute__((used)) static const char marker[] = "zivlet-nfc-names-1";
C
cat >"$T/openssl.c" <<'C'
extern void *EVP_CIPHER_CTX_new(void);
void *uses_openssl(void) { return EVP_CIPHER_CTX_new(); }
C
cat >"$T/lzo.c" <<'C'
extern int lzo1x_decompress_safe(void);
int uses_lzo(void) { return lzo1x_decompress_safe(); }
C
cat >"$T/path.c" <<'C'
const char *where = "/Users/x/build";
C
grep -v 'ZSTD_decompressStream' "$T/entry.c" >"$T/nozstd.c"

# archive <name> <arch> <minos> <c files...>: one object per file, merged into <name>.a.
archive() {
    local name=$1 arch=$2 minos=$3 objects=() file; shift 3
    for file in "$@"; do
        xcrun clang -c -arch "$arch" -mmacosx-version-min="$minos" -o "$T/$name-$(basename "$file" .c).o" "$T/$file"
        objects+=("$T/$name-$(basename "$file" .c).o")
    done
    xcrun libtool -static -o "$T/$name.a" "${objects[@]}" 2>/dev/null
}
verify() { "$ROOT/Vendor/verify-archive.sh" --archive "$T/$1.a" 2>&1; }
refused() {
    local out; out=$(verify "$1") && fail "$1.a passed: $out"
    assert_contains "$out" "$2"
}

archive clean arm64 26.0 entry.c crypto.c marker.c
out=$(verify clean) || fail "a clean arm64 26.0 archive was refused: $out"
assert_contains "$out" "clean.a: arm64, minos 26.0, CommonCrypto only, NFC patch, no build paths"

archive intel x86_64 26.0 entry.c crypto.c marker.c
refused intel "not arm64 only"
archive old arm64 14.0 entry.c crypto.c marker.c
refused old "minos 14.0"
archive openssl arm64 26.0 entry.c crypto.c marker.c openssl.c
refused openssl "EVP_CIPHER_CTX_new"
# zstd has a function of its own named like OpenSSL's: fine when the archive defines it, refused when nothing does.
echo 'const char *ERR_getErrorString(int c); const char *zstd_text(int c) { return ERR_getErrorString(c); }' >"$T/errname.c"
echo 'const char *ERR_getErrorString(int c); const char *ERR_getErrorString(int c) { return c ? "x" : ""; }' >"$T/errbody.c"
archive zstdname arm64 26.0 entry.c crypto.c marker.c errname.c errbody.c
out=$(verify zstdname) || fail "zstd's own ERR_getErrorString was refused: $out"
archive errmissing arm64 26.0 entry.c crypto.c marker.c errname.c
refused errmissing "_ERR_getErrorString"
archive zstdopenssl arm64 26.0 entry.c crypto.c marker.c errname.c errbody.c openssl.c
refused zstdopenssl "EVP_CIPHER_CTX_new"
archive nopbkdf arm64 26.0 entry.c aesonly.c marker.c
refused nopbkdf "_CCKeyDerivationPBKDF"
archive nozstd arm64 26.0 nozstd.c crypto.c marker.c
refused nozstd "lacks _ZSTD_decompressStream"
archive lzo arm64 26.0 entry.c crypto.c marker.c lzo.c
refused lzo "lzo2 or an XML parser"
archive unpatched arm64 26.0 entry.c crypto.c
refused unpatched "no NFC patch marker"
archive leak arm64 26.0 entry.c crypto.c marker.c path.c
refused leak "build path"

assert_fails "$ROOT/Vendor/verify-archive.sh" not-a-component
assert_fails "$ROOT/Vendor/verify-archive.sh" --archive "$T/missing.a"
echo "PASS test-verify-archive"

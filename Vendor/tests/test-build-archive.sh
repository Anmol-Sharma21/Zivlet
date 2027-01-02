#!/usr/bin/env bash
# build-archive.sh packages libarchive 3.8.11 (NFC patch) with xz 5.8.4, zstd 1.5.7 and lz4 1.10.0 as the static
# CArchive.xcframework: arm64, macOS 26.0, CommonCrypto only, no build path. Builds once when the xcframework is
# missing (minutes), then only checks. Our own small C checker, linked against the built
# library, proves the patch: ZIP, 7z and pax header names are NFC for NFC and NFD inputs, through the UTF-8
# entry API and through a re-pack (the locale API keeps the bytes it is given, which is why EngineArchive never uses
# it); and AES-256 ZIP: the right password reads, a wrong one is refused, and
# the system's libarchive (the library Archive Utility and bsdtar use) reads our output. Passwords come from stdin.
source "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WORK=${ZIVLET_VENDOR_WORK:-$ROOT/Vendor}
X=$WORK/out/CArchive.xcframework
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
[[ -f "$X/Info.plist" ]] || nice -n 10 "$ROOT/Vendor/build-archive.sh" >/dev/null
assert_file "$X/Info.plist"
lib=$(find "$X" -name 'libCArchive.a' | head -1); assert_file "$lib"
headers=$(find "$X" -type d -name Headers | head -1)
assert_file "$headers/CArchive/archive.h"
assert_file "$headers/CArchive/module.modulemap"
assert_file "$WORK/out/CArchive.sha256"
out=$(ZIVLET_VENDOR_WORK=$WORK "$ROOT/Vendor/verify-archive.sh" CArchive 2>&1) || fail "verify-archive.sh refused: $out"
log=$(ls -t "$WORK"/logs/archive-build-*.log 2>/dev/null | head -1); assert_file "$log"
assert_contains "$(cat "$log")" "load average"

cat >"$T/check.c" <<'C'
/* Zivlet's checker for the vendored libarchive: writes our own archives, then reads their raw header bytes. */
#include <archive.h>
#include <archive_entry.h>
#include <locale.h>
#include <stdio.h>
#include <string.h>
static const char *NFC = "caf\xc3\xa9" ".txt", *NFD = "cafe\xcc\x81" "-twin.txt";
static const char BODY[] = "Zivlet archive check: the body of every entry.\n";
static char password[128];

static int add(struct archive *a, const char *name, int utf8) {
    struct archive_entry *e = archive_entry_new();
    if (utf8) archive_entry_set_pathname_utf8(e, name); else archive_entry_copy_pathname(e, name);
    archive_entry_set_filetype(e, AE_IFREG); archive_entry_set_perm(e, 0644);
    archive_entry_set_size(e, (la_int64_t)strlen(BODY));
    int r = archive_write_header(a, e);
    if (r == ARCHIVE_OK) archive_write_data(a, BODY, strlen(BODY));
    archive_entry_free(e);
    return r;
}

static int write_names(const char *path, const char *format, int utf8, int aes) {
    struct archive *a = archive_write_new();
    int r = archive_write_set_format_by_name(a, format);
    if (!strcmp(format, "7zip")) r |= archive_write_set_options(a, "7zip:compression=store");
    if (aes) r |= archive_write_set_options(a, "zip:encryption=aes256") | archive_write_set_passphrase(a, password);
    r |= archive_write_open_filename(a, path) | add(a, NFC, utf8) | add(a, NFD, utf8);
    r |= archive_write_close(a);
    archive_write_free(a);
    return r;
}

/* Copies every entry of <in> into a new ZIP <out>: a re-pack, names as the reader hands them over. */
static int repack(const char *in, const char *out) {
    struct archive *r = archive_read_new(), *w = archive_write_new();
    struct archive_entry *e; char buf[4096]; la_ssize_t n; int rc = 0;
    archive_read_support_format_zip(r);
    archive_write_set_format_zip(w);
    if (archive_read_open_filename(r, in, 10240) || archive_write_open_filename(w, out)) return 1;
    while (archive_read_next_header(r, &e) == ARCHIVE_OK) {
        rc |= archive_write_header(w, e);
        while ((n = archive_read_data(r, buf, sizeof buf)) > 0) archive_write_data(w, buf, (size_t)n);
    }
    rc |= archive_write_close(w);
    archive_read_free(r); archive_write_free(w);
    return rc;
}

/* 0 when every entry reads back with <pw>; the error text otherwise. */
static const char *read_back(const char *path, const char *pw) {
    static char message[256];
    struct archive *a = archive_read_new(); struct archive_entry *e; char buf[4096]; la_ssize_t n;
    archive_read_support_format_zip(a); archive_read_add_passphrase(a, pw);
    if (archive_read_open_filename(a, path, 10240)) return "open failed";
    message[0] = 0;
    while (!message[0] && archive_read_next_header(a, &e) == ARCHIVE_OK) {
        while ((n = archive_read_data(a, buf, sizeof buf)) > 0) {}
        if (n < 0) snprintf(message, sizeof message, "%s", archive_error_string(a)); /* before the next header */
    }
    archive_read_free(a);
    return message[0] ? message : NULL;
}

static long count(const char *path, const char *needle, size_t len) {
    static char data[1 << 20]; FILE *f = fopen(path, "rb"); if (!f) return -1;
    size_t size = fread(data, 1, sizeof data, f); fclose(f); long found = 0;
    for (size_t i = 0; i + len <= size; i++) if (!memcmp(data + i, needle, len)) found++;
    return found;
}

int main(int argc, char **argv) {
    setlocale(LC_CTYPE, "UTF-8");
    if (!fgets(password, sizeof password, stdin)) return 2;
    password[strcspn(password, "\n")] = 0;
    char p[1024]; const char *dir = argv[1]; int bad = 0;
    printf("%s\n", archive_version_details());
    const char *formats[] = {"zip", "7zip", "pax"};
    for (int utf8 = 0; utf8 < 2; utf8++) for (int f = 0; f < 3; f++) {
        snprintf(p, sizeof p, "%s/names-%s-%d", dir, formats[f], utf8);
        if (write_names(p, formats[f], utf8, 0)) { printf("FAIL write %s\n", p); bad = 1; continue; }
        long nfd = f == 1 ? count(p, "e\0\x01\x03", 4) : count(p, "e\xcc\x81", 3);
        long nfc = f == 1 ? count(p, "\xe9\0", 2) : count(p, "\xc3\xa9", 2);
        printf("%s utf8-api=%d nfd=%ld nfc=%ld\n", formats[f], utf8, nfd, nfc);
        /* The UTF-8 API (EngineArchive's only one) gives NFC; the locale API keeps the bytes it is given. */
        if (utf8 ? (nfd != 0 || nfc < 2) : nfd < 1) bad = 1;
    }
    char in[1024], out[1024];
    snprintf(in, sizeof in, "%s/names-zip-0", dir); snprintf(out, sizeof out, "%s/repacked.zip", dir);
    long stored_nfd = count(in, "e\xcc\x81", 3);
    printf("repack source nfd=%ld; ", stored_nfd);
    if (repack(in, out)) { printf("FAIL repack\n"); bad = 1; }
    printf("repacked nfd=%ld\n", count(out, "e\xcc\x81", 3));
    if (count(out, "e\xcc\x81", 3) != 0) bad = 1;
    snprintf(p, sizeof p, "%s/aes.zip", dir);
    if (write_names(p, "zip", 1, 1)) { printf("FAIL aes write\n"); bad = 1; }
    const char *right = read_back(p, password), *wrong = read_back(p, "not-the-password");
    printf("aes right=%s wrong=%s\n", right ? right : "ok", wrong ? wrong : "ok");
    if (right || !wrong || !strstr(wrong, "Incorrect passphrase")) bad = 1;
    return bad;
}
C
cat >"$T/system.c" <<'C'
/* Reads our AES ZIP with the system's /usr/lib/libarchive (no SDK header: our own declarations of its API). */
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
struct archive; struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_add_passphrase(struct archive *, const char *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
int main(int argc, char **argv) {
    char pw[128], buf[4096]; struct archive_entry *e; ssize_t n = 0; long total = 0; int entries = 0;
    if (!fgets(pw, sizeof pw, stdin)) return 2;
    pw[strcspn(pw, "\n")] = 0;
    struct archive *a = archive_read_new();
    archive_read_support_format_zip(a); archive_read_add_passphrase(a, pw);
    if (archive_read_open_filename(a, argv[1], 10240)) return 1;
    while (archive_read_next_header(a, &e) == 0) {
        entries++;
        while ((n = archive_read_data(a, buf, sizeof buf)) > 0) total += n;
        if (n < 0) break;
    }
    archive_read_free(a);
    printf("system libarchive: %d entries, %ld bytes\n", entries, total);
    return n < 0 || entries != 2;
}
C
xcrun clang -O1 -mmacosx-version-min=26.0 -I "$headers/CArchive" -o "$T/check" "$T/check.c" "$lib" -lz -lbz2 \
    -liconv || fail "the checker does not link against libCArchive.a"
xcrun clang -O1 -mmacosx-version-min=26.0 -o "$T/system" "$T/system.c" -larchive || fail "no system libarchive"
head -c 12 /dev/urandom | xxd -p >"$T/secret"; chmod 600 "$T/secret" # a bounded read: no SIGPIPE under pipefail
report=$("$T/check" "$T" <"$T/secret") || fail "the checker failed: $report"
for want in "libarchive 3.8.11" "liblzma/5.8.4" "libzstd/1.5.7" "liblz4/1.10.0" "zip utf8-api=1 nfd=0" \
    "7zip utf8-api=1 nfd=0" "pax utf8-api=1 nfd=0" "repacked nfd=0" \
    "aes right=ok wrong=Incorrect passphrase"; do
    assert_contains "$report" "$want"
done
system=$("$T/system" "$T/aes.zip" <"$T/secret") || fail "the system libarchive could not read our AES ZIP: $system"
assert_contains "$system" "2 entries"
echo "PASS test-build-archive"

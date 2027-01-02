#!/usr/bin/env bash
# fuzz-cfb.sh: without a toolchain it says "not run" and exits 3; a folder without swiftc is refused; with
# one (a stand-in here) it compiles the reader alone and runs for the time asked. Also: the sources it compiles import
# nothing but the system's Foundation, CommonCrypto and Security.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
ENGINE=Packages/ZivletKit/Sources/EngineOfficeCrypto
mkdir -p "$T/repo/Scripts" "$T/repo/Fuzz" "$T/repo/$ENGINE" "$T/seeds" "$T/empty"
cp "$ROOT/Scripts/fuzz-cfb.sh" "$T/repo/Scripts/"
cp -R "$ROOT/Fuzz/cfb" "$T/repo/Fuzz/"
cp -R "$ROOT/$ENGINE/" "$T/repo/$ENGINE/"
unset ZIVLET_FUZZ_TOOLCHAIN ZIVLET_FUZZ_SEEDS

run() {  # sets out and status
    status=0
    out=$("$T/repo/Scripts/fuzz-cfb.sh" "$@" 2>&1) || status=$?
}

run
assert_eq "$status" 3 "without a toolchain"
assert_eq "$out" "not run: needs a Swift toolchain with libFuzzer (ZIVLET_FUZZ_TOOLCHAIN)"
run soon
assert_eq "$status" 2 "a time that is no number"

export ZIVLET_FUZZ_TOOLCHAIN="$T/empty"
run
assert_eq "$status" 2 "a folder without swiftc"
assert_contains "$out" "no usr/bin/swiftc"

# A stand-in toolchain: its compiler notes its arguments and leaves a program that notes its own.
export ZIVLET_FUZZ_TOOLCHAIN="$T/toolchain" ZIVLET_FUZZ_SEEDS="$T/seeds" NOTES="$T/notes"
mkdir -p "$T/toolchain/usr/bin" "$NOTES"
cat >"$T/toolchain/usr/bin/swiftc" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$NOTES/compile"
while (($# > 1)); do [[ "$1" == -o ]] && program=$2; shift; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >"$NOTES/run"\n' >"$program"
chmod +x "$program"
STUB
chmod +x "$T/toolchain/usr/bin/swiftc"
run 7
assert_eq "$status" 0 "with a toolchain: $out"
compiled=$(<"$NOTES/compile")
assert_contains "$compiled" "-sanitize=fuzzer,address"
for source in CFB/CFBReader Agile/AgileDescriptorXML Standard/StandardInfo Package/OfficeProbe OfficeLimits FuzzTarget; do
    assert_contains "$compiled" "$ENGINE/$source.swift"
done
assert_contains "$compiled" "Fuzz/cfb/LLVMFuzzerEntry.swift"
assert_contains "$(<"$NOTES/run")" "-max_total_time=7"
assert_contains "$(<"$NOTES/run")" "$T/seeds"

# What is compiled alone imports system modules only.
foreign=$(grep -hE '^[[:space:]]*(@[a-zA-Z_]+ )?(public |internal |private )?import ' \
    "$ROOT/$ENGINE"/{CFB,Crypto,Agile,Standard,Package}/*.swift \
    "$ROOT/$ENGINE"/{OfficeLimits,OfficeCryptoError,FuzzTarget}.swift |
    grep -vxE 'import (Foundation|CommonCrypto|Compression|Security)' || true)
assert_eq "$foreign" "" "only Foundation, CommonCrypto, Compression and Security are imported"
echo "ok: fuzz-cfb"

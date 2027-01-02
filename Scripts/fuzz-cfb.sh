#!/usr/bin/env bash
# Fuzzes the Office container reader with libFuzzer and AddressSanitizer: Scripts/fuzz-cfb.sh [seconds].
# Xcode's Swift has no libFuzzer runtime, so ZIVLET_FUZZ_TOOLCHAIN names a swift.org toolchain (the folder holding
# usr/bin/swiftc). Without one nothing runs and the exit status is 3, which is not a pass. Crash files land in
# build/fuzz-cfb/crashes; replay them with zivlet-cfb-fuzz. ZIVLET_FUZZ_SEEDS may name a folder of starting files;
# otherwise zivlet-cfb-fuzz makes them.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$REPO_ROOT/Packages/ZivletKit/Sources/EngineOfficeCrypto"
OUT="$REPO_ROOT/build/fuzz-cfb"
seconds=${1:-60}

if [[ ! "$seconds" =~ ^[1-9][0-9]*$ ]]; then
    echo "usage: Scripts/fuzz-cfb.sh [seconds]" >&2
    exit 2
fi
if [[ -z "${ZIVLET_FUZZ_TOOLCHAIN:-}" ]]; then
    echo "not run: needs a Swift toolchain with libFuzzer (ZIVLET_FUZZ_TOOLCHAIN)"
    exit 3
fi
swiftc="$ZIVLET_FUZZ_TOOLCHAIN/usr/bin/swiftc"
if [[ ! -x "$swiftc" ]]; then
    echo "error: no usr/bin/swiftc in $ZIVLET_FUZZ_TOOLCHAIN" >&2
    exit 2
fi

mkdir -p "$OUT/corpus" "$OUT/crashes"
"$swiftc" -parse-as-library -swift-version 6 -sanitize=fuzzer,address -O -module-name CFBFuzz \
    "$ENGINE"/{CFB,Crypto,Agile,Standard,Package}/*.swift \
    "$ENGINE"/{OfficeLimits,OfficeCryptoError,FuzzTarget}.swift \
    "$REPO_ROOT/Fuzz/cfb/LLVMFuzzerEntry.swift" -o "$OUT/cfb-fuzz"

seeds=${ZIVLET_FUZZ_SEEDS:-$OUT/seeds}
if [[ -z "${ZIVLET_FUZZ_SEEDS:-}" ]]; then
    (cd "$REPO_ROOT/Packages/ZivletKit" && swift run -j 3 zivlet-cfb-fuzz --seeds "$seeds")
fi
# New inputs go to the first folder; the seeds are only read.
"$OUT/cfb-fuzz" -max_total_time="$seconds" -artifact_prefix="$OUT/crashes/" "$OUT/corpus" "$seeds"

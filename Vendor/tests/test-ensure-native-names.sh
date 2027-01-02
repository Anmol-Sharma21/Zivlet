#!/usr/bin/env bash
# ensure-native.sh asks vendor.sh for every binary target that Package.swift needs. Builds nothing.
source "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
cp "$ROOT/Vendor/ensure-native.sh" "$T/"
printf '#!/bin/sh\nprintf "%%s\\n" "$@"\n' >"$T/vendor.sh"
chmod +x "$T/vendor.sh"
asked=$("$T/ensure-native.sh" | sort)
needed=$(grep -oE 'Vendor/out/[A-Za-z]+\.xcframework' "$ROOT/Packages/ZivletKit/Package.swift" |
    sed 's#.*/##; s#\.xcframework##' | sort -u)
[[ -n "$needed" ]] || fail "no binary targets found in Package.swift"
assert_eq "$asked" "$needed" "ensure-native.sh and Package.swift differ"
echo "PASS test-ensure-native-names"

#!/usr/bin/env bash
# Collects the licence texts that ship in Contents/Resources/Licenses: one <name>.txt per component in
# Vendor/licenses.json (its licence files, the copyright comments of each notice file, and the holders its source
# files name), rust-crates.txt for every
# crate in zivlet-svg's tree, and an index.html linking them with the acknowledgements some licences ask for.
# Usage: Scripts/collect-licences.sh        (output: Vendor/out/licenses, or LICENSES_OUT)
set -euo pipefail
source "$(dirname "$0")/env.sh"
MANIFEST=$REPO_ROOT/Vendor/licenses.json
SRC=$REPO_ROOT/Vendor/src; DOWNLOADS=$REPO_ROOT/Vendor/downloads
CARGO_HOME=${ZIVLET_CARGO_HOME:-$REPO_ROOT/Vendor/downloads/cargo-home}
OUT=${LICENSES_OUT:-$REPO_ROOT/Vendor/out/licenses}
mkdir -p "$OUT"

field() { jq -r --arg n "$1" ".components[] | select(.name == \$n) | .$2" "$MANIFEST"; }
crate_dir() { ls -d "$CARGO_HOME"/registry/src/*/"$1-$2" 2>/dev/null | head -1; }

# Prints one licence file of a component from its source tree, its verified tarball or the cargo registry.
licence_text() {
    local name=$1 version=$2 source=$3 file=$4 archive
    case "$source" in
        src) cat "$SRC/$name-$version/$file" ;;
        tarball)
            archive=$(ls "$DOWNLOADS/$name-$version"/* | head -1)
            tar -xOf "$archive" "$(tar -tf "$archive" | grep -E "(^|/)$file\$" | head -1)"
            ;;
        crate) cat "$(crate_dir "$name" "$version")/$file" ;;
    esac
}

write_component() {
    local name=$1 version source file
    version=$(field "$name" version); source=$(field "$name" source)
    {
        printf '%s %s\nLicence: %s\nShips: %s\nUpstream: %s\n' "$name" "$version" "$(field "$name" spdx)" \
            "$(field "$name" ships)" "$(field "$name" url)"
        while IFS= read -r file; do
            printf '\n===== %s =====\n\n' "$file"
            licence_text "$name" "$version" "$source" "$file"
        done < <(jq -r --arg n "$name" '.components[] | select(.name == $n) | .files[]' "$MANIFEST")
        while IFS= read -r file; do
            printf '\n===== %s (its notice) =====\n\n' "$file"
            licence_text "$name" "$version" "$source" "$file" | copyright_comments
        done < <(jq -r --arg n "$name" '.components[] | select(.name == $n) | (.notices // [])[]' "$MANIFEST")
        write_holders "$name" "$version"
    } >"$OUT/$name.txt"
}

# The comment at the top of a source file, up to its first line of code, and every later comment with a copyright
# notice (libarchive's archive_entry.c has one in the middle); formatter switches are left out.
copyright_comments() {
    perl -0777 -ne '
        my $top = s{\A((?:\s*(?:/\*.*?\*/|//[^\n]*))+)}{}s ? $1 : "";
        my @later = grep { /copyright.*(?:\d{4}|\(c\))/i } m{/\*.*?\*/|(?:^[ \t]*//[^\n]*\n)+}gms;
        print join("\n", map { s/\n*\z/\n/r } grep { length } $top =~ s/^\n+//r, @later);' | sed '/clang-format/d'
}

# The holders named only in the headers of the source files under the licence above, from the directories in the
# manifest'"'"'s "holders" (source "src" only). A few belong to files of other platforms, which are not built.
write_holders() {
    local name=$1 version=$2 dirs=() dir
    while IFS= read -r dir; do dirs+=("$SRC/$name-$version/$dir"); done \
        < <(jq -r --arg n "$name" '.components[] | select(.name == $n) | (.holders // [])[]' "$MANIFEST")
    ((${#dirs[@]})) || return 0
    printf '\n===== Copyright holders named in the source files =====\n\n'
    find "${dirs[@]}" -maxdepth 1 -name '*.[ch]' -exec grep -hoE 'Copyright .*[0-9©)].*[A-Za-z].*' {} + |
        sed -E 's/[[:space:]]+/ /g; s/ ?\*?\/?$//' | LC_ALL=C sort -u
}

# Every crate linked into CZivletSVG, with the licence files it ships (LICENSE*, COPYING*, NOTICE*).
write_crates() {
    local name version licence dir file
    {
        echo "Rust crates statically linked into Zivlet through zivlet-svg (resvg 0.47.0)."
        while read -r name version licence; do
            [[ "$name" == "zivlet_svg" ]] && continue
            printf '\n######## %s %s (%s) ########\n' "$name" "${version#v}" "$licence"
            dir=$(crate_dir "$name" "${version#v}")
            for file in "$dir"/LICEN[CS]E* "$dir"/COPYING* "$dir"/NOTICE*; do
                [[ -f "$file" ]] || continue
                printf '\n===== %s =====\n\n' "$(basename "$file")"
                cat "$file"
            done
        done < <("$REPO_ROOT/Scripts/crates.sh")
    } >"$OUT/rust-crates.txt"
}

write_index() {
    local name
    {
        echo '<!doctype html><html><head><meta charset="utf-8"><title>Zivlet acknowledgements</title></head><body>'
        echo '<h1>Third-party software in Zivlet</h1><p>Zivlet is free software under GPL-3.0-or-later.</p>'
        echo '<h2>Acknowledgements</h2><ul>'
        jq -r '.components[] | select(.acknowledgement != null) | "<li>\(.acknowledgement)</li>"' "$MANIFEST"
        echo '</ul><h2>Components and their licences</h2><ul>'
        for name in $(jq -r '.components[].name' "$MANIFEST"); do
            printf '<li><a href="%s.txt">%s %s</a> (%s)</li>\n' "$name" "$name" "$(field "$name" version)" \
                "$(field "$name" spdx)"
        done
        echo '<li><a href="rust-crates.txt">Rust crates used by the SVG renderer</a></li></ul></body></html>'
    } >"$OUT/index.html"
}

for name in $(jq -r '.components[].name' "$MANIFEST"); do write_component "$name"; done
write_crates
write_index
echo "collected $(jq '.components | length' "$MANIFEST") licences and the crate list into $OUT"

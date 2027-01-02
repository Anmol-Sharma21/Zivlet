#!/usr/bin/env bash
# What a failed or refused version leaves in the appcast feed: nothing. Stand-in Sparkle tools make generate_appcast
# fail in each way make-appcast.sh looks for; the feed must be as it was, with and without an earlier appcast. Then
# release-channel.sh names the channel of a version or refuses it, and add-to-feed.sh takes a refused DMG out again,
# so that it cannot block the releases after it. No key, keychain or real feed is used.
source "$(dirname "$0")/../../Vendor/tests/lib.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(tmpdir); trap 'rm -rf "$T"' EXIT
export SPARKLE_ED_PRIVATE_KEY=not-a-key ZIVLET_DOWNLOAD_URL_PREFIX=https://downloads.example.org/zivlet/
export ZIVLET_VENDOR_WORK=$T/vendor ZIVLET_RELEASE_NOTES_DIR=$T/notes
unset ZIVLET_SPARKLE_ACCOUNT
TOOLS=$T/vendor/out/sparkle-tools
mkdir -p "$TOOLS/bin" "$T/notes"
awk '$1 == "sparkle" { print $4 }' "$ROOT/Vendor/versions.lock" >"$TOOLS/.zivlet-sha256"
echo "A note." >"$T/notes/0.2.1.md"
cat >"$TOOLS/bin/generate_appcast" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
channel=""; [[ " $* " != *" --channel beta "* ]] || channel="<s:channel>beta</s:channel>"
dir=${@: -1}
item() { # <attributes>
    version=$(ls -t "$dir" | sed -n 's/^Zivlet-\(.*\)\.dmg$/\1/p' | head -1)
    printf '<rss xmlns:s="urn:x"><channel><item><s:shortVersionString>%s</s:shortVersionString>%s<enclosure %s/></item></channel></rss>' \
        "$version" "$channel" "$1" >"$dir/appcast.xml"
}
echo delta >"$dir/Zivlet9-8.delta"
case "$FAKE" in
    dies) echo "<rss><half" >"$dir/appcast.xml"; exit 9 ;;
    vanishes) rm -f "$dir/appcast.xml"; exit 9 ;;
    malformed) echo "<rss><half" >"$dir/appcast.xml" ;;
    unsigned) item 'url="x"' ;;
    good) item 's:edSignature="x"' ;;
esac
EOF
chmod +x "$TOOLS/bin/generate_appcast"
listing() { (cd "$1" && find . -type f | sort | while IFS= read -r f; do echo "$f $(shasum <"$f")"; done); }

for FAKE in dies vanishes malformed unsigned; do
    export FAKE
    for had in feed empty-feed none; do
        dir=$T/$FAKE-$had; mkdir "$dir"; echo dmg >"$dir/Zivlet-0.2.1.dmg"
        case "$had" in
            feed) echo "<rss>the old feed</rss>" >"$dir/appcast.xml"; echo old >"$dir/Zivlet8-7.delta" ;;
            empty-feed) : >"$dir/appcast.xml" ;;
        esac
        before=$(listing "$dir")
        code=0; "$ROOT/Scripts/make-appcast.sh" "$dir" >"$T/out" 2>&1 || code=$?
        [[ "$code" != 0 ]] || fail "$FAKE must fail"
        assert_eq "$(listing "$dir")" "$before" "$FAKE, $had: the folder is as it was: $(<"$T/out")"
    done
done

# A version is stable, a beta, or not for the feed.
for version in 0.2.1 1.0.0 10.20.30; do assert_eq "$("$ROOT/Scripts/release-channel.sh" "$version")" stable "$version"; done
for version in 0.5.0-beta 0.3.0-beta.1 0.3.0-beta.12; do
    assert_eq "$("$ROOT/Scripts/release-channel.sh" "$version")" beta "$version"
done
for version in 0.3.0-rc.1 0.1.0-alpha 0.3.0-beta1 0.3.0-betatest 0.3.0-rc.1-beta 1.0 v1.0.0 "" "1.0.0 "; do
    code=0; out=$("$ROOT/Scripts/release-channel.sh" "$version" 2>&1) || code=$?
    assert_eq "$code" 2 "version [$version]"
    assert_contains "$out" "neither a stable version (1.2.3) nor a beta (1.2.3-beta or 1.2.3-beta.1)"
done

add() { code=0; out=$("$ROOT/Scripts/add-to-feed.sh" "$@" 2>&1) || code=$?; }
new() { mkdir -p "$T/built"; echo "$2" >"$T/built/Zivlet-$1.dmg"; echo "$T/built/Zivlet-$1.dmg"; }
export FAKE=good
feed=$T/feed
add "$(new 0.2.0 one)" "$feed"; assert_eq "$code" 0 "a stable version: $out"
assert_file "$feed/Zivlet-0.2.0.dmg"
assert_eq "$(stat -f %Lp "$feed")" 700 "the feed folder is private"
add "$(new 0.3.0-beta.1 two)" "$feed"; assert_eq "$code" 0 "a beta: $out"
assert_contains "$(<"$feed/appcast.xml")" "<s:channel>beta</s:channel>"

before=$(listing "$feed")
add "$(new 0.3.0-rc.1 three)" "$feed"; assert_eq "$code" 2 "a release candidate"
assert_eq "$(listing "$feed")" "$before" "nothing of a refused version was copied"
add "$(new 0.3.0-rc.1 three)" "$T/never"; assert_no_file "$T/never"
FAKE=unsigned add "$(new 0.3.0 four)" "$feed"; assert_eq "$code" 1 "an unsigned version"
assert_eq "$(listing "$feed")" "$before" "the new DMG is out again"
FAKE=dies add "$(new 0.2.0 rebuilt)" "$feed"; [[ "$code" != 0 ]] || fail "a rebuilt version that fails"
assert_eq "$(listing "$feed")" "$before" "the DMG that was there before is back"
add "$(new 0.3.0 four)" "$feed"; assert_eq "$code" 0 "the next release is not blocked: $out"
add "$T/built/none.dmg" "$feed"; assert_eq "$code" 2 "no such DMG"
echo "PASS test-release-feed"

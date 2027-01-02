#!/usr/bin/env bash
# Passwords stay out of argv, the Keychain and the logs. Refuses, in App, Worker and the
# package's Sources: a `--password` flag or a `password=` value on a line that builds a command line (argv shows in
# `ps`; comment lines are skipped); any Keychain item API, comments included (no password is ever stored);
# SecCreateSharedWebCredentialPassword outside SystemPasswordSuggester.swift (Suggest only); and a Logger or os_log
# line that interpolates an identifier named password, secret or passphrase, or a JobSecret, at any privacy level; and
# a call to qpdf's R2–R5 encryption setters in any source, C++ included (Lock writes R6 AES-256 only); and
# code that would write Office 2007's Standard encryption or RC4 (Lock writes Agile AES-256 only).
# Lines are checked one at a time: an interpolation on a later line of a multi-line log call is not seen.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCES=()
for dir in "$REPO_ROOT/App" "$REPO_ROOT/Worker" "$REPO_ROOT/Packages/ZivletKit/Sources"; do
    [[ -d "$dir" ]] && SOURCES+=("$dir")
done
status=0

# Prints the matches of an extended pattern in Swift files (file:line:text), comment lines left out when asked.
matches() {
    local pattern=$1 skip_comments=${2:-no}
    local found
    found=$(grep -rnE --include='*.swift' -- "$pattern" "${SOURCES[@]}" || true)
    if [[ "$skip_comments" == yes ]]; then
        found=$(grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' <<<"$found" || true)
    fi
    printf '%s' "$found"
}

refuse() {
    local found=$1 message=$2
    [[ -z "$found" ]] && return 0
    printf '%s\n' "$found" >&2
    echo "error: $message" >&2
    status=1
}

argv='"--password|(arguments|argv|args|executable|launch)[^/]*password='
refuse "$(matches "$argv" yes)" "a password on a command line (argv shows in ps; send it inside the worker request)"

keychain='SecItemAdd|SecItemCopyMatching|SecItemUpdate|SecItemDelete|kSecClass'
refuse "$(matches "$keychain")" "a Keychain item API (Zivlet never stores a password)"

generator=$(matches 'SecCreateSharedWebCredentialPassword' yes | grep -v '/SystemPasswordSuggester\.swift:' || true)
refuse "$generator" "SecCreateSharedWebCredentialPassword outside SystemPasswordSuggester.swift"

logged='(Logger|logger|os_log|log)[.(].*\\\([^)]*([Pp]assword|[Ss]ecret|[Pp]assphrase|JobSecret)'
refuse "$(matches "$logged" yes)" "a password or secret is logged; log counts and outcomes only"

weak=$(grep -rnE --include='*.swift' --include='*.cc' --include='*.cpp' --include='*.hh' --include='*.h' \
    -- 'setR[2-5]Encryption' "${SOURCES[@]}" || true)
refuse "$weak" "RC4 or AES-128 encryption is written (Lock writes R6 AES-256 only)"

old_office='StandardEncryptor|writeStandard|cipherAlgorithm=\\?"RC4'
refuse "$(matches "$old_office")" "Office's Standard encryption or RC4 is written (Lock writes Agile AES-256 only)"

exit $status

#!/usr/bin/env bash
# The appcast channel of a version: `stable` for 1.2.3, which everyone is offered, `beta` for 1.2.3-beta
# and 1.2.3-beta.1, which only people who opted in are. Anything else (an alpha, a release candidate) has no channel:
# exit 2, so that nobody is offered it by mistake. Alphas are handed out without the feed (release-local.sh).
# Usage: Scripts/release-channel.sh <version>
set -euo pipefail
VERSION=${1-}
NUMBERS='[0-9]+\.[0-9]+\.[0-9]+'
if [[ "$VERSION" =~ ^$NUMBERS$ ]]; then echo stable; exit 0; fi
if [[ "$VERSION" =~ ^$NUMBERS-beta(\.[0-9]+)?$ ]]; then echo beta; exit 0; fi
echo "error: version [$VERSION] is neither a stable version (1.2.3) nor a beta (1.2.3-beta or 1.2.3-beta.1)," \
    "so it cannot go into the appcast" >&2
exit 2

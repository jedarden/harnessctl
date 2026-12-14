#!/usr/bin/env bash
set -Eeuo pipefail

[[ $# -eq 0 || ( $# -eq 1 && $1 == --fast ) ]] || {
    echo 'Usage: scripts/definition-of-done.sh [--fast]' >&2
    exit 2
}

# The repository gate keeps bootstrap adoption optional for ordinary local
# development.  The shared bootstrap checkout is available on the release
# host, so include that acceptance check when this verifier runs there.
if [[ -z "${BOOTSTRAP_SOURCE:-}" && -d /home/coding/bootstrap/.git ]]; then
    export BOOTSTRAP_SOURCE=/home/coding/bootstrap
fi

exec bash scripts/check.sh

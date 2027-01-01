#!/usr/bin/env bash
#
# aberp_version_test.sh — the version text the launchers build in.
# Exit 0 = all pass; non-zero = failure.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/aberp_version.sh"

fails=0
check() { # <description> <expected> [mode]
  local got
  got="$(aberp_build_version "$R" "${3:-}")"
  if [[ "$got" == "$2" ]]; then
    echo "[ ok ] $1 → $2"
  else
    echo "[FAIL] $1 → expected '$2', got '$got'" >&2
    fails=$((fails + 1))
  fi
}

R="$(mktemp -d "${TMPDIR:-/tmp}/aberp-version.XXXXXX")"
trap 'rm -rf "$R"' EXIT
g() { git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
check "not a git checkout" "dev"
g init -q
mkdir -p "$R/apps/aberp-ui/ui"; lock="$R/apps/aberp-ui/ui/package-lock.json"
echo 1 >"$R/f"; echo 1 >"$lock"; g add .; g commit -qm one
g branch -M main
sha="$(g rev-parse --short=7 HEAD)"

check "an unpublished commit" "dev $sha"
g update-ref refs/remotes/origin/PROD_v2.9.0 HEAD
g update-ref refs/remotes/origin/PROD_v2.10.0 HEAD
check "published twice, on main: the highest" "2.10.0"
g tag PROD_v2.9.0
g checkout -q -B PROD_v2.9.0 refs/remotes/origin/PROD_v2.9.0
check "published twice: the checked-out one" "2.9.0"
check "dev launcher on a published commit" "dev $sha" dev
touch "$R/untracked"
check "an untracked file does not count" "2.9.0"
echo 2 >"$lock"
check "npm install rewrote the lockfile" "2.9.0"
echo 2 >"$R/f"
check "a tracked file was edited" "2.9.0-modified"
g commit -qam two
check "release branch with a local commit on top" "dev $(g rev-parse --short=7 HEAD)"

[[ $fails -eq 0 ]] && { echo "[pass] all version checks passed"; exit 0; }
echo "[fail] ${fails} check(s) failed" >&2
exit 1

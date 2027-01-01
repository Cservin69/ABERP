#!/usr/bin/env bash
#
# run_desktop_ui_bundle_test.sh — the dev launcher must rebuild the SPA bundle
# when its sources changed (the window shows ui/dist, not Vite), and must not
# when nothing did. Sources the REAL ui_bundle_stale() from run_desktop.sh.
#
# Exit 0 = all pass; non-zero = failure.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
ABERP_RUN_DESKTOP_LIB_ONLY=1 source "${SCRIPT_DIR}/../run_desktop.sh"

fails=0
check() { # <description> <stale|fresh>
  local got=fresh
  ui_bundle_stale "$UI" && got=stale
  if [[ "$got" == "$2" ]]; then
    echo "[ ok ] $1 → $2"
  else
    echo "[FAIL] $1 → expected $2, got $got" >&2
    fails=$((fails + 1))
  fi
}

UI="$(mktemp -d "${TMPDIR:-/tmp}/aberp-ui-bundle.XXXXXX")"
trap 'rm -rf "$UI"' EXIT
mkdir -p "$UI/src/lib" "$UI/static" "$UI/dist" "$UI/node_modules"

# A tree whose bundle was just built and recorded.
settle() {
  echo a >"$UI/src/lib/a.ts"
  echo b >"$UI/src/lib/b.ts"
  echo '{}' >"$UI/package.json"
  echo '{}' >"$UI/package-lock.json"
  echo built >"$UI/dist/index.html"
  ui_bundle_record "$UI"
}

check "no bundle yet" stale
settle; check "nothing changed since the build" fresh
settle; touch "$UI/package-lock.json"; check "npm install only touched the lockfile" fresh
settle; echo a2 >"$UI/src/lib/a.ts"; check "a source file was edited" stale
settle; rm "$UI/src/lib/b.ts"; check "a source file was deleted" stale
settle; echo '{"x":1}' >"$UI/package-lock.json"; check "a dependency changed" stale
ui_version="dev aaaaaaa"; settle; ui_version="dev bbbbbbb"; check "another commit is checked out" stale
settle; echo other >"$UI/dist/index.html"; check "the bundle came from another build" stale
settle; rm "$UI/node_modules/.aberp-ui-bundle.sha256"; check "a bundle nobody recorded" stale

[[ $fails -eq 0 ]] && { echo "[pass] all bundle checks passed"; exit 0; }
echo "[fail] ${fails} check(s) failed" >&2
exit 1

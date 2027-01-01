#!/usr/bin/env bash
#
# run_prod.sh — S165 (created) / S167 (hardened) — PRODUCTION launcher.
#
# Compiles the `aberp` backend AND the `aberp-ui` Tauri shell with
# `--features production` — the COMPILE-TIME switch that:
#   - flips the NAV endpoint to api.onlineszamla.nav.gov.hu
#   - lifts the dev-build refusal gate (assert_endpoint_allowed)
#   - drops the `TEST-` invoice-number prefix
#   - arms the loud red boot banner
#   - enforces the seller.toml identity sanity check (tax 24904362-2-41)
#
# The three hülye-biztos guards below make a wrong-environment launch
# structurally impossible:
#   #1: ABERP_TENANT is forced to `prod` (matches build_profile.rs).
#   #2: ABERP_DB is forced to ~/.aberp/prod/aberp.duckdb (per-tenant
#       data isolation — dev DBs are physically separate files).
#   #3: cargo build/run pass `--features production`. A binary built
#       without it physically cannot reach the prod NAV endpoint
#       (see apps/aberp/src/build_profile.rs).
#
# What's S167-new vs the original S165 one-liner:
#   - Pre-flight: warn (don't fail) if ~/.aberp/prod/seller.toml is
#     missing. The boot path drives a NeedsSellerConfig wizard either
#     way, but the operator should know what's coming.
#   - Pre-flight: warn (don't fail) on missing first-launch touchfile.
#     The SPA's first-prod-launch modal handles it, but a heads-up
#     is friendlier than a surprise.
#   - Banner: explicit "PRODUCTION BUILD — real NAV, real money,
#     tenant=prod" line before cargo starts. Bilingual EN+HU.
#
# Anything still NOT in scope here:
#   - codesigning / notarising the binary (linker-adhoc is what we use;
#     see run_desktop.sh PR-52 note for the rationale).
#   - tagging the release. That's release.sh's job.
#
# Usage:
#   ./run/run_prod.sh
#   ./run/run_prod.sh --help

set -euo pipefail

# ---------- self-syntax-check (mirrors run_desktop.sh PR-55) ----------------
if ! bash -n "$0" 2>/dev/null; then
  echo "[fail] $0 failed 'bash -n' syntax check — refusing to run" >&2
  bash -n "$0"
  exit 2
fi

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly PROD_TENANT="prod"
readonly PROD_HOME="${HOME}/.aberp/${PROD_TENANT}"
readonly PROD_SELLER_TOML="${PROD_HOME}/seller.toml"
readonly PROD_FIRST_LAUNCH_TOUCHFILE="${PROD_HOME}/.first-launch-acknowledged"
readonly PROD_DB="${PROD_HOME}/aberp.duckdb"
# ADR-0111 addendum 2 — the LaunchAgent backend's pinned TLS fingerprint.
readonly PROD_FINGERPRINT_FILE="${HOME}/.aberp/serve/${PROD_TENANT}/loopback.fingerprint.sha256"

# shellcheck source=lib/aberp_launch_agent.sh
source "${REPO_ROOT}/run/lib/aberp_launch_agent.sh"

# Operator-facing constant — single source of truth so a future endpoint
# change updates this banner too. Mirrors what nav_endpoint_base_url()
# returns when IS_PRODUCTION_BUILD is true; if they diverge, that's a
# bug in this script, not in the binary (the binary IS truth).
readonly PROD_NAV_HOST="api.onlineszamla.nav.gov.hu"

# ---------- accidental-test-run artifact self-clear -------------------------
# Running ./run/run_desktop.sh (tenant=test) from inside the PROD install
# drops test-tenant runtime files into the working tree. run_desktop.sh's
# default `./aberp.duckdb` resolves against the Tauri shell's cwd, i.e.
# apps/aberp-ui/ (see run_desktop.sh "Resolve the db path"). Two of those
# files are UNTRACKED and NOT gitignored, so they trip the Frankenstein
# refusal below even though they are harmless noise:
#   apps/aberp-ui/.aberp-db-writer.test.lock   0-byte writer-lock file
#                                              (crates/aberp-db db_writer_lock.rs)
#   apps/aberp-ui/aberp.duckdb.ckpt-ok         ADR-0095 §4 checkpoint marker
#                                              (crates/aberp-snapshot crash_safe.rs)
# The repo-local aberp.duckdb / .wal / .audit.log are gitignored, do not
# block, and are deliberately LEFT ALONE (deleting a database buys nothing).
#
# PROD-DATA-SAFE BY CONSTRUCTION: prod pins ABERP_DB to the absolute
# ~/.aberp/prod/aberp.duckdb (guard #2 below) and never opens the repo-local
# DB; this function only ever names the two exact paths above under
# <repo>/apps/aberp-ui, never anything under ~/.aberp/.
#
# Removes an allowlisted file ONLY if it is a regular, non-symlink, UNTRACKED
# file AND no live process holds the writer lock (lsof). A tracked file, an
# unknown file, or a held lock is left untouched — the guard that follows then
# decides exactly as before. Each removal is logged on one line.
clear_accidental_test_artifacts() {
  local repo_root="$1" dir name f holders
  dir="${repo_root}/apps/aberp-ui"
  local -a present=()
  for name in ".aberp-db-writer.test.lock" "aberp.duckdb.ckpt-ok"; do
    f="${dir}/${name}"
    [[ -e "$f" || -L "$f" ]] || continue
    if [[ -L "$f" || ! -f "$f" ]]; then
      echo "[auto-clear] SKIP ${f} — not a regular file" >&2; continue
    fi
    if git -C "$repo_root" ls-files --error-unmatch -- "apps/aberp-ui/${name}" >/dev/null 2>&1; then
      echo "[auto-clear] SKIP ${f} — tracked by git" >&2; continue
    fi
    present+=("$f")
  done
  [[ ${#present[@]} -gt 0 ]] || return 0
  if ! command -v lsof >/dev/null 2>&1; then
    echo "[auto-clear] lsof not found — cannot prove the writer lock is free; clearing nothing" >&2
    return 0
  fi
  # A live test run holds the lock; the marker belongs to that same run, so
  # skip everything while ANY allowlisted file is held.
  for f in "${present[@]}"; do
    holders="$(lsof -t -- "$f" 2>/dev/null | tr '\n' ' ' || true)"
    if [[ -n "${holders// /}" ]]; then
      echo "[auto-clear] SKIP all — ${f} is held by pid(s) ${holders}(a test run is live); clearing nothing" >&2
      return 0
    fi
  done
  for f in "${present[@]}"; do
    if rm -f -- "$f"; then
      echo "[auto-clear] removed stale accidental test-run artifact: ${f}" >&2
    else
      echo "[auto-clear] could not remove ${f}" >&2
    fi
  done
}

# Test seam: sourcing with ABERP_RUN_PROD_LIB_ONLY=1 loads the helper above
# without running the launch flow. (run/tests/run_prod_autoclear_test.sh runs
# the REAL script end-to-end instead; this is for ad-hoc sourcing.)
if [[ "${ABERP_RUN_PROD_LIB_ONLY:-0}" == "1" ]]; then
  return 0 2>/dev/null || exit 0
fi

# ---------- colour helpers (no-op when stderr is not a terminal) ------------
if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
  c_red=$'\033[1;31m'; c_yel=$'\033[1;33m'; c_grn=$'\033[1;32m'
  c_dim=$'\033[2m';    c_rst=$'\033[0m'
else
  c_red=""; c_yel=""; c_grn=""; c_dim=""; c_rst=""
fi

# ---------- arg parsing -----------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) sed -n '2,42p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "${c_red}[fail]${c_rst} unknown flag: $1" >&2; exit 2 ;;
  esac
done

# ---------- hülye-biztos guard #1: tenant=prod ------------------------------
export ABERP_TENANT="$PROD_TENANT"

# ---------- hülye-biztos guard #2: explicit prod paths ----------------------
export ABERP_DB="$PROD_DB"
mkdir -p "$PROD_HOME"

# ---------- pre-flight: heads-up advisories (NOT fatal) ---------------------
# The Rust boot path (serve::sanity_check_environment in S166) is the
# authoritative gate. These warn-only checks just give the operator
# situational awareness so a wizard-prompt isn't a surprise.
if [[ ! -f "$PROD_SELLER_TOML" ]]; then
  echo "${c_yel}[heads-up]${c_rst} ${PROD_SELLER_TOML} is missing." >&2
  echo "           The first launch will route you through the seller-config wizard." >&2
  echo "${c_yel}[figyelem]${c_rst} A ${PROD_SELLER_TOML} fájl hiányzik." >&2
  echo "           Az első indításnál az eladó-beállító varázsló jelenik meg." >&2
fi

if [[ ! -f "$PROD_FIRST_LAUNCH_TOUCHFILE" ]]; then
  echo "${c_yel}[heads-up]${c_rst} First-launch ceremony has not been completed yet." >&2
  echo "           The SPA will block all main routes behind a confirmation modal." >&2
  echo "           You will need to type ${c_yel}ABERP${c_rst} (uppercase, exact) to proceed." >&2
  echo "${c_yel}[figyelem]${c_rst} Az első éles indítás ceremónia még nem zárult le." >&2
  echo "           A program egy megerősítő ablakot mutat — gépeld be: ${c_yel}ABERP${c_rst}" >&2
fi

# ---------- the loud banner -------------------------------------------------
# Operator-facing situational-awareness — the binary's own banner (in
# print_boot_banner, serve.rs:204) prints AFTER cargo finishes building.
# This one prints BEFORE, so the operator knows what they're about to
# launch without having to wait through the compile.
echo
echo "${c_red}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${c_rst}" >&2
echo "${c_red}  ⚠️  PRODUCTION BUILD — REAL NAV — REAL MONEY${c_rst}" >&2
echo "${c_yel}      ÉLES UZEM — VALÓDI NAV — VALÓDI PÉNZ${c_rst}" >&2
echo "${c_red}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${c_rst}" >&2
echo "${c_red}  tenant=${PROD_TENANT}${c_rst}" >&2
echo "${c_red}  NAV endpoint: https://${PROD_NAV_HOST}/invoiceService/v3/${c_rst}" >&2
echo "${c_red}  DB:           ${PROD_DB}${c_rst}" >&2
echo "${c_red}  seller.toml:  ${PROD_SELLER_TOML}${c_rst}" >&2
# ADR-0111 — make an armed Thunderbolt-Bridge listener impossible to miss.
if [[ -n "${ABERP_REMOTE_BIND:-}" ]]; then
  echo "${c_yel}  REMOTE:       https://${ABERP_REMOTE_BIND} on ${ABERP_REMOTE_IFACE:-bridge0}, peer ${ABERP_REMOTE_PEER:-<unset: boot will refuse>}${c_rst}" >&2
fi
echo "${c_red}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${c_rst}" >&2
echo >&2

# ---------- pre-flight: Frankenstein-build refusal (S200 / PR-200) ----------
# Refuses to compile-and-launch from a tree the operator has hand-edited
# (uncommitted changes) OR a HEAD that doesn't match any origin/PROD_v*
# release branch. Both checks together prevent the failure mode where
# Ervin's recovery dance (cp'ing files to "fix" a prior cutover failure)
# leaves the tree dirty AND no longer pointed at a known release ref —
# the resulting binary is a one-off Frankenstein with no provenance.
#
# Opt-out: ABERP_SKIP_GIT_CHECK=1 (for dev workflows that intentionally
# launch from main or a feature branch — never for real prod).
if [[ "${ABERP_SKIP_GIT_CHECK:-0}" != "1" ]]; then
  # Clear known-harmless accidental-test-run noise first; the check below is
  # unchanged and still refuses on anything else (see the function's header).
  clear_accidental_test_artifacts "$REPO_ROOT"

  if [[ -n "$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]]; then
    echo "${c_red}❌ Working tree has uncommitted changes — refusing to launch a Frankenstein build.${c_rst}" >&2
    echo "${c_red}   A munkakönyvtár nincs tiszta — Frankenstein-bináris indítása megtagadva.${c_rst}" >&2
    echo >&2
    echo "   Recommended: ./run/upgrade_prod.sh <PROD_vX.Y>  (single-command clean upgrade)" >&2
    echo "   Manual:      git status, then git reset --hard origin/<your-branch> + git clean -fd" >&2
    echo "   Bypass:      ABERP_SKIP_GIT_CHECK=1 ./run/run_prod.sh  (dev workflows only)" >&2
    echo >&2
    exit 1
  fi

  # Confirm HEAD matches some origin/PROD_v* branch tip. A detached HEAD
  # or a feature branch reaching here means the operator launched
  # something other than a published release — refuse.
  local_head="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null)"
  matched_branch=""
  while IFS= read -r remote_branch; do
    [[ -z "$remote_branch" ]] && continue
    remote_head="$(git -C "$REPO_ROOT" rev-parse "$remote_branch" 2>/dev/null || true)"
    if [[ -n "$remote_head" && "$local_head" == "$remote_head" ]]; then
      matched_branch="$remote_branch"
      break
    fi
  done < <(git -C "$REPO_ROOT" for-each-ref --format='%(refname:short)' refs/remotes/origin/PROD_v* 2>/dev/null || true)

  if [[ -z "$matched_branch" ]]; then
    echo "${c_red}❌ HEAD doesn't match any origin/PROD_v* branch — refusing to launch.${c_rst}" >&2
    echo "${c_red}   A HEAD nem egyezik egyik origin/PROD_v* branch-csel sem — indítás megtagadva.${c_rst}" >&2
    echo >&2
    echo "   HEAD is at: $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')" >&2
    echo >&2
    echo "   Recommended: ./run/upgrade_prod.sh <PROD_vX.Y>  (single-command clean upgrade)" >&2
    echo "   Bypass:      ABERP_SKIP_GIT_CHECK=1 ./run/run_prod.sh  (dev workflows only)" >&2
    echo >&2
    exit 1
  fi
  echo "${c_grn}✓ HEAD matches ${matched_branch} — safe to launch.${c_rst}" >&2
  echo >&2
else
  echo "${c_yel}[bypass] ABERP_SKIP_GIT_CHECK=1 — skipping Frankenstein-build refusal.${c_rst}" >&2
  echo "${c_yel}[bypass] ABERP_SKIP_GIT_CHECK=1 — Frankenstein-ellenőrzés kikapcsolva.${c_rst}" >&2
  echo >&2
fi

# ---------- pre-flight: free port 5173 (stale-Vite cleanup) ----------------
# Defense-in-depth: the S169 release binary embeds the SPA via
# tauri/custom-protocol and does NOT touch :5173 at runtime. But Ervin
# may have a leftover `npm run dev` from the 2026-05-30 workaround when
# the binary still needed Vite. A zombie Vite on :5173 is harmless to
# the new binary, but it's dangling state worth clearing before launch.
# lsof ships preinstalled on macOS.
if lsof -ti :5173 >/dev/null 2>&1; then
  stale_pid="$(lsof -ti :5173)"
  echo "${c_yel}[stale] port 5173 in use by pid ${stale_pid} (likely Vite from earlier workaround). Killing.${c_rst}" >&2
  echo "${c_yel}[ragadt] az 5173-as port pid=${stale_pid} kezeli (valószínűleg régi Vite). Kilövöm.${c_rst}" >&2
  kill "$stale_pid" 2>/dev/null || true
  sleep 1
  if lsof -ti :5173 >/dev/null 2>&1; then
    echo "${c_red}[fail] port 5173 still in use after kill — investigate manually: lsof -i :5173${c_rst}" >&2
    echo "${c_red}[hiba] az 5173-as port a kill után is foglalt — nézz utána kézzel: lsof -i :5173${c_rst}" >&2
    exit 1
  fi
  echo "${c_grn}[ ok ] port 5173 freed${c_rst}" >&2
fi

# ---------- hülye-biztos guard #3: compile + run with production feature ---
# Build BOTH binaries: the Tauri shell (aberp-ui) is what the operator
# launches; it spawns the aberp CLI as a subprocess for serve/keychain
# reads. Both must be built with --features production so the compile-
# time gate covers both halves of the process group.
cd "$REPO_ROOT" || { echo "${c_red}[fail]${c_rst} repo not at $REPO_ROOT" >&2; exit 2; }

# ---------- ADR-0111 addendum 2: attach to the LaunchAgent backend ---------
# If the always-on backend (ch.aben.aberp.serve) is loaded, this window must
# attach to it — a second spawned backend would hit the single-writer lock.
# The code decides, not the operator: no env vars to remember. A loaded but
# unusable agent fails CLOSED; it never falls back to spawning. An installed
# but stopped agent (upgrade_prod.sh stops it for the swap) is restarted on the
# freshly built aberp below, then attached to.
attach_to_agent() {
  export ABERP_REMOTE_URL
  export ABERP_REMOTE_FINGERPRINT
  ABERP_REMOTE_URL="$(aberp_agent_url)"
  ABERP_REMOTE_FINGERPRINT="$(tr -d '[:space:]' < "$PROD_FINGERPRINT_FILE")"
  echo "${c_grn}[attach]${c_rst} backend runs as LaunchAgent ${ABERP_AGENT_LABEL} — this window attaches to ${ABERP_REMOTE_URL}" >&2
  echo "${c_grn}[attach]${c_rst} a háttér-szolgáltatás fut — az ablak ehhez csatlakozik" >&2
}
agent_decision="$(aberp_agent_decide "$REPO_ROOT" "$PROD_FINGERPRINT_FILE")"
case "$agent_decision" in
  attach) attach_to_agent ;;
  start)
    echo "${c_yel}[agent]${c_rst} LaunchAgent ${ABERP_AGENT_LABEL} is installed but stopped — it is restarted on this build after compiling" >&2
    ;;
  spawn) ;;
  fail:*)
    echo "${c_red}[fail]${c_rst} $(aberp_agent_fail_message "$agent_decision")" >&2
    exit 3
    ;;
esac

# S169 / PR-169 — build the SPA into ui/dist BEFORE cargo build.
# tauri::generate_context!() embeds frontendDist (= apps/aberp-ui/ui/dist)
# at compile time. ui/dist is gitignored, so a fresh prod clone has no
# built SPA; raw `cargo build` would link an aberp-ui binary with empty
# embedded assets, and the tauri:// scheme handler would 404 — at which
# point the WebView falls back to devUrl and the operator sees a blank
# window. The SPA build below + custom-protocol feature on the tauri
# dep (apps/aberp-ui/Cargo.toml) together make the release binary
# self-contained (no Vite needed).
# Built into the screens and the backend; the top bar shows it.
# shellcheck source=lib/aberp_version.sh
source "${REPO_ROOT}/run/lib/aberp_version.sh"
ABERP_BUILD_VERSION="$(aberp_build_version "$REPO_ROOT")"
export ABERP_BUILD_VERSION
echo "${c_dim}[build] version ${ABERP_BUILD_VERSION}${c_rst}" >&2

readonly UI_DIR="${REPO_ROOT}/apps/aberp-ui/ui"
readonly UI_DIST="${UI_DIR}/dist"

echo "${c_dim}[ui] (cd apps/aberp-ui/ui && npm install --silent)${c_rst}" >&2
(cd "$UI_DIR" && npm install --silent) \
  || { echo "${c_red}[fail]${c_rst} npm install in $UI_DIR failed" >&2; exit 4; }

echo "${c_dim}[ui] (cd apps/aberp-ui/ui && npm run build)${c_rst}" >&2
(cd "$UI_DIR" && npm run build) \
  || { echo "${c_red}[fail]${c_rst} npm run build in $UI_DIR failed" >&2; exit 4; }

if [[ ! -s "$UI_DIST/index.html" ]]; then
  echo "${c_red}[fail]${c_rst} SPA build did not produce $UI_DIST/index.html" >&2
  echo "        the Tauri binary will embed nothing and fall back to devUrl." >&2
  echo "${c_red}[hiba]${c_rst} A SPA build nem hozta létre a $UI_DIST/index.html fájlt;" >&2
  echo "        a Tauri bináris üresen embedelne, a WebView devUrl-re esne vissza." >&2
  exit 4
fi
echo "${c_grn}[ ok ]${c_rst} SPA built; $UI_DIST/index.html present" >&2

if [[ "$agent_decision" == "attach" ]]; then
  # The agent is executing target/release/aberp right now; never relink a
  # running binary. Only upgrade_prod.sh replaces it (agent stopped first).
  echo "${c_dim}[build] skipping aberp (the LaunchAgent runs it; upgrade_prod.sh owns rebuilds)${c_rst}" >&2
else
  echo "${c_dim}[build] cargo build --release --features production --bin aberp${c_rst}" >&2
  cargo build --release --features production --bin aberp
fi

echo "${c_dim}[build] cargo build --release --features production --bin aberp-ui${c_rst}" >&2
cargo build --release --features production --bin aberp-ui

if [[ "$agent_decision" == "start" ]]; then
  echo "${c_yel}[agent]${c_rst} starting ${ABERP_AGENT_LABEL} on the new build (a keychain prompt for 'aberp' may appear: Always Allow)" >&2
  echo "${c_yel}[agent]${c_rst} szolgáltatás indítása (kulcskarika-kérdésnél: Always Allow)" >&2
  aberp_agent_start "$REPO_ROOT" \
    || { echo "${c_red}[fail]${c_rst} could not start LaunchAgent ${ABERP_AGENT_LABEL}" >&2; exit 3; }
  # Up to 3 minutes: a rebuilt binary's first keychain reads wait for the operator's click.
  agent_decision="$(ABERP_AGENT_HEALTH_TRIES=180 aberp_agent_decide "$REPO_ROOT" "$PROD_FINGERPRINT_FILE")"
  if [[ "$agent_decision" != "attach" ]]; then
    echo "${c_red}[fail]${c_rst} $(aberp_agent_fail_message "$agent_decision")" >&2
    exit 3
  fi
  attach_to_agent
fi

echo
echo "${c_grn}[launch]${c_rst} starting ABERP in PRODUCTION mode..." >&2
echo "${c_grn}[launch]${c_rst} (Ctrl-C in this terminal exits the app gracefully.)" >&2
echo >&2

ABERP_TENANT="$PROD_TENANT" ABERP_DB="$PROD_DB" \
  cargo run --release --features production --bin aberp-ui

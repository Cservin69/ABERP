# shellcheck shell=bash
# aberp_version.sh — the version text built into the screens and the backend.
#
# Releases are PROD_vX.Y.Z branches; the crates themselves all say 0.0.0. The
# launchers resolve the text here and pass it to the build as
# ABERP_BUILD_VERSION (read by ui/vite.config.ts and apps/aberp/src/serve.rs).
# It is compiled in on purpose: asking git at run time would report the checkout,
# not the build that is actually running.
#
# Usage: aberp_build_version <repo_root> [dev]
#   2.37.5             HEAD is published as origin/PROD_v2.37.5
#   dev 37b82ac        any other commit, or always when called with "dev"
#   ...-modified       tracked files differ from that commit (package-lock.json
#                      aside: the launchers' own `npm install` may rewrite it)
aberp_build_version() {
  local root="$1" mode="${2:-}" sha branch refs="" version=""
  sha="$(git -C "$root" rev-parse --short=7 HEAD 2>/dev/null)" || { echo "dev"; return 0; }
  if [[ "$mode" != "dev" ]]; then
    refs="$(git -C "$root" for-each-ref --points-at HEAD --sort=-v:refname \
      --format='%(refname)' 'refs/remotes/origin/PROD_v*' 2>/dev/null || true)"
    # One commit can carry two releases (2.37.1 and 2.37.2 do). The branch that
    # is checked out decides; without one, the highest.
    branch="$(git -C "$root" branch --show-current 2>/dev/null || true)"
    if [[ -n "$branch" ]] && grep -qxF "refs/remotes/origin/${branch}" <<<"$refs"; then
      version="${branch#PROD_v}"
    elif [[ -n "$refs" ]]; then
      version="$(head -n 1 <<<"$refs")"
      version="${version#refs/remotes/origin/PROD_v}"
    fi
  fi
  [[ -n "$version" ]] || version="dev ${sha}"
  if [[ -n "$(git -C "$root" status --porcelain --untracked-files=no \
    -- . ':(exclude)apps/aberp-ui/ui/package-lock.json' 2>/dev/null)" ]]; then
    version="${version}-modified"
  fi
  echo "$version"
}

#!/usr/bin/env bash
#
# Decides which Flarum releases the scheduled refresh builds.
#
# For each major line in versions.json, takes the latest stable flarum/core
# release on Packagist and builds it when:
#   - this repository has no release for it yet (a new Flarum release);
#   - its archives are older than MAX_AGE_DAYS (default 7), so they pick up
#     dependency fixes;
#   - `composer audit` reports an advisory for the composer.lock of any of its
#     archives (other than those the skeleton or versions.json ignores), or
#     the release has no composer-locks.tar.gz to audit;
#   - FORCE is true.
#
# Usage:
#   GITHUB_REPOSITORY=flarum/installation-packages bin/refresh-plan.sh
#
# Prints a JSON array of the versions to build (["v2.1.0"]) on stdout, and the
# reason for each decision on stderr. Needs gh, jq, curl, php and composer.

set -euo pipefail

: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required (e.g. flarum/installation-packages)}"
MAX_AGE_DAYS=${MAX_AGE_DAYS:-7}
FORCE=${FORCE:-false}
REPO="$GITHUB_REPOSITORY"
ROOT=$(cd "$(dirname "$0")/.." && pwd)

log() { echo "$*" >&2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

curl -fsSL https://repo.packagist.org/p2/flarum/core.json -o "$WORK/core.json"

# Days since an ISO 8601 time, as a whole number.
age_in_days() {
  php -r 'echo intdiv(time() - strtotime($argv[1]), 86400);' "$1"
}

# Exits non-zero if any archive's lock file has an advisory that is not
# ignored, or there is nothing to audit.
audit_release() {
  local tag=$1 major=$2 dir="$WORK/locks-$1"
  mkdir -p "$dir"
  gh release download "$tag" --repo "$REPO" --pattern composer-locks.tar.gz --dir "$dir" 2> /dev/null || return 1
  tar -xzf "$dir/composer-locks.tar.gz" -C "$dir"
  local found=0 failed=0
  for lock in "$dir"/*/composer.lock; do
    found=1
    if ! (cd "$(dirname "$lock")" && "$ROOT/bin/ignore-advisories.sh" "$major" >&2); then
      log "  could not apply the advisories versions.json ignores"
      return 1
    fi
    if ! composer audit --locked --no-interaction --abandoned=report --format=summary \
        --working-dir="$(dirname "$lock")" >&2; then
      log "  advisory in $(basename "$(dirname "$lock")")"
      failed=1
    fi
  done
  [[ $found == 1 && $failed == 0 ]]
}

build=()
for major in $(jq -r 'keys[]' "$ROOT/versions.json"); do
  version=$(jq -r '.packages["flarum/core"][].version' "$WORK/core.json" \
    | grep -E "^v?$major\.[0-9]+\.[0-9]+$" | sort -V | tail -1 || true)
  if [[ -z "$version" ]]; then
    log "$major.x: no stable flarum/core release on Packagist, skipping"
    continue
  fi
  tag="v${version#v}"

  if [[ "$FORCE" == "true" ]]; then
    log "$tag: forced"
    build+=("$tag")
    continue
  fi

  if ! built=$(gh release view "$tag" --repo "$REPO" --json assets \
      -q '.assets[] | select(.name == "SHA256SUMS") | .updatedAt' 2> /dev/null) || [[ -z "$built" ]]; then
    log "$tag: no release yet"
    build+=("$tag")
    continue
  fi

  age=$(age_in_days "$built")
  if (( age >= MAX_AGE_DAYS )); then
    log "$tag: built $age days ago"
    build+=("$tag")
    continue
  fi

  if ! audit_release "$tag" "$major"; then
    log "$tag: advisories in its dependencies, or no lock files to audit"
    build+=("$tag")
    continue
  fi

  log "$tag: up to date (built $age days ago, no unignored advisories)"
done

if [[ ${#build[@]} -eq 0 ]]; then
  echo '[]'
else
  jq -cn '$ARGS.positional' --args "${build[@]}"
fi

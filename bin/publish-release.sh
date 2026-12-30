#!/usr/bin/env bash
#
# Publishes the built archives of a Flarum release as the assets of a GitHub
# release in this repository, tagged with the Flarum version (v2.1.0).
#
# A first build creates the release. A rebuild replaces its assets and notes,
# and deletes assets the rebuild no longer produces (a dropped PHP version).
#
# Usage:
#   FLARUM_VERSION=v2.1.0 PACKAGES_DIR=dist bin/publish-release.sh
#
# PACKAGES_DIR holds the archives and, under meta/, the build details that
# bin/build.sh writes. The composer.json and composer.lock of every archive are
# published as composer-locks.tar.gz, which bin/refresh-plan.sh audits.
#
# Needs the gh CLI with a token that can write releases (GH_TOKEN), and
# GITHUB_REPOSITORY. RUN_URL, if set, is linked from the notes.

set -euo pipefail

: "${FLARUM_VERSION:?FLARUM_VERSION is required (e.g. v2.1.0)}"
: "${PACKAGES_DIR:?PACKAGES_DIR is required (dir containing the built packages)}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required (e.g. flarum/installation-packages)}"

TAG="v${FLARUM_VERSION#v}"
VERSION="${TAG#v}"
MAJOR="${VERSION%%.*}"
REPO="$GITHUB_REPOSITORY"
ROOT=$(cd "$(dirname "$0")/.." && pwd)

cd "$PACKAGES_DIR"
shopt -s nullglob
archives=(flarum-*.zip flarum-*.tar.gz)
shopt -u nullglob
if [[ ${#archives[@]} -eq 0 ]]; then
  echo "No archives in $PACKAGES_DIR" >&2
  exit 1
fi

# --- Lock files -------------------------------------------------------------

[[ -d meta/locks ]] || { echo "No lock files in $PACKAGES_DIR/meta/locks" >&2; exit 1; }
tar -czf composer-locks.tar.gz -C meta/locks .

# --- Checksums --------------------------------------------------------------

if command -v sha256sum > /dev/null; then
  sha256sum "${archives[@]}" | sort -k2 > SHA256SUMS
else
  shasum -a 256 "${archives[@]}" | sort -k2 > SHA256SUMS
fi

# --- Notes ------------------------------------------------------------------

if [[ "$MAJOR" == "2" ]]; then
  docs_url="https://docs.flarum.org/install#installing-by-unpacking-an-archive"
else
  docs_url="https://docs.flarum.org/$MAJOR.x/install#installing-by-unpacking-an-archive"
fi
download="https://github.com/$REPO/releases/download/$TAG"

# One row per PHP version and layout, newest PHP first.
rows=$(
  for f in "${archives[@]}"; do
    [[ "$f" == *.zip ]] || continue
    base=${f%.zip}
    php=${base##*-php}
    [[ "$base" == *-no-public-dir-* ]] && public=No || public=Yes
    printf '%s\t%s\t%s\n' "$php" "$public" "$base"
  done | sort -t$'\t' -k1,1rV -k2,2r | while IFS=$'\t' read -r php public base; do
    echo "| $php | $public | [zip]($download/$base.zip) · [tar.gz]($download/$base.tar.gz) |"
  done
)

skeleton=$(php -r '
  $v = [];
  foreach (glob("meta/*.json") as $f) { $v[] = json_decode(file_get_contents($f), true)["skeleton"]; }
  echo implode(", ", array_unique($v));
')
audit_exceptions=$(jq -r --arg m "$MAJOR" '
  .[$m].ignore_advisories // {} | [.[]] | select(length > 0)
  | ", other than those explained in its `composer.json`, and " + (map(rtrimstr(".")) | join("; "))
' "$ROOT/versions.json")
built=$(date -u +%Y-%m-%d)
notes=$(mktemp)
trap 'rm -f "$notes"' EXIT

{
  echo "Installation archives for Flarum $VERSION, for hosts without SSH access or Composer. Unpack the archive that matches your PHP version into your web root, then open the site to run the installer. See [Installing by unpacking an archive]($docs_url)."
  echo
  echo "Use a **No** (no public directory) archive if you cannot point your web root at Flarum's \`public\` directory, as on most shared hosting."
  echo
  echo "| PHP | Public directory | Download |"
  echo "|-----|------------------|----------|"
  echo "$rows"
  echo
  echo "- \`flarum/core\` $VERSION, skeleton \`flarum/flarum\` $skeleton, with the extension manager bundled."
  echo "- Built $built${RUN_URL:+ by [this workflow run]($RUN_URL)}. Every archive passed \`composer audit\` (no known security advisories at build time$audit_exceptions) and a smoke test: web installer, command-line install with every bundled extension enabled, forum and API."
  if [[ -n "$audit_exceptions" ]]; then
    echo "- **Before you install or update extensions:** Composer 2.9 and later refuse to until you add the advisory above to your \`composer.json\`. See [Blocked by security advisories](https://docs.flarum.org/$MAJOR.x/update#blocked-by-security-advisories)."
  fi
  echo "- SHA-256 checksums are in \`SHA256SUMS\`."
} > "$notes"

# --- Release ----------------------------------------------------------------

# Pre-releases are never Latest. A stable release is Latest only if no
# published stable release has a higher version, so a 1.x build never takes
# Latest from 2.x.
prerelease=false
[[ "$VERSION" == *-* ]] && prerelease=true
latest=false
if [[ "$prerelease" == false ]]; then
  highest=$( { gh release list --repo "$REPO" --exclude-pre-releases --limit 200 --json tagName -q '.[].tagName'; echo "$TAG"; } | sort -V | tail -1)
  [[ "$highest" == "$TAG" ]] && latest=true
fi

title="Flarum $VERSION"
if gh release view "$TAG" --repo "$REPO" > /dev/null 2>&1; then
  echo "Updating release $TAG"
  gh release upload "$TAG" "${archives[@]}" composer-locks.tar.gz SHA256SUMS --repo "$REPO" --clobber
  # Delete assets this build did not produce.
  while read -r asset; do
    keep=false
    for f in "${archives[@]}" composer-locks.tar.gz SHA256SUMS; do
      [[ "$asset" == "$f" ]] && keep=true
    done
    if [[ "$keep" == false ]]; then
      echo "Deleting stale asset $asset"
      gh release delete-asset "$TAG" "$asset" --repo "$REPO" --yes
    fi
  done < <(gh release view "$TAG" --repo "$REPO" --json assets -q '.assets[].name')
  gh release edit "$TAG" --repo "$REPO" --title "$title" --notes-file "$notes" \
    --prerelease="$prerelease" --latest="$latest"
else
  echo "Creating release $TAG"
  gh release create "$TAG" "${archives[@]}" composer-locks.tar.gz SHA256SUMS --repo "$REPO" \
    --target "${GITHUB_SHA:-main}" --title "$title" --notes-file "$notes" \
    --prerelease="$prerelease" --latest="$latest"
fi

echo "Published https://github.com/$REPO/releases/tag/$TAG"

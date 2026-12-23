#!/bin/bash -l

# Regenerates the "Installing by unpacking an archive" download table in a
# Flarum docs `install.md` so it points at the freshly-built packages for a
# given version.
#
# The table is rebuilt from the package files that actually exist on disk, so
# it always matches what was produced (PHP versions x bundles x formats). Only
# the markdown table block is rewritten; the rest of the file is untouched.
#
# Usage:
#   FLARUM_VERSION=v2.1.0 \
#   PACKAGES_DIR=dist \
#   INSTALL_MD=/path/to/docs/install.md \
#   bin/update-docs-table.sh
#
# The links point at the assets of the GitHub release for the version
# (DOWNLOAD_BASE, default
# https://github.com/flarum/installation-packages/releases/download/<version>).
#
# The version label shown in the first column is the major line (e.g. 2.x).

set -euo pipefail

: "${FLARUM_VERSION:?FLARUM_VERSION is required (e.g. v2.0.0-rc.5)}"
: "${PACKAGES_DIR:?PACKAGES_DIR is required (dir containing the built packages)}"
: "${INSTALL_MD:?INSTALL_MD is required (path to the docs install.md)}"

# Normalise: ensure a single leading 'v'.
full_version="v${FLARUM_VERSION#v}"

# Major line for the raw URL path, e.g. "2.x"; and the exact version shown in
# the table's first column, e.g. "2.0.0-rc.5".
version_no_v="${full_version#v}"
IFS='.' read -ra parts <<< "$version_no_v"
major_line="${parts[0]}.x"
display_version="$version_no_v"

DOWNLOAD_BASE=${DOWNLOAD_BASE:-https://github.com/flarum/installation-packages/releases/download/$full_version}

# Build the table rows from the files present in PACKAGES_DIR.
# File format: flarum-<full_version>[-no-public-dir]-php<X>.<zip|tar.gz>
rows=""
# Order newest PHP version first (descending), with a stable filename tiebreak
# so bundles/formats within a PHP version keep a deterministic order. We prefix
# each file with its PHP version, version-sort descending, then strip it.
sorted_files=$(
  for f in "$PACKAGES_DIR"/*; do
    bn=$(basename "$f")
    if [[ "$bn" != flarum-*.zip && "$bn" != flarum-*.tar.gz ]]; then
      continue
    fi
    v=$(echo "$bn" | sed -E 's/.*-php([0-9]+\.[0-9]+)\.(zip|tar\.gz)$/\1/')
    printf '%s\t%s\n' "$v" "$bn"
  done | sort -t$'\t' -k1,1rV -k2,2 | cut -f2-
)
for file in $sorted_files; do
  # Only consider our package archives.
  case "$file" in
    flarum-*.zip|flarum-*.tar.gz) ;;
    *) continue ;;
  esac

  # PHP version: the digits after "-php" up to the extension.
  php=$(echo "$file" | sed -E 's/.*-php([0-9]+\.[0-9]+)\.(zip|tar\.gz)$/\1/')

  # Public path: "No" when the no-public-dir bundle, "Yes" otherwise.
  if [[ "$file" == *"-no-public-dir-"* ]]; then
    public="No"
  else
    public="Yes"
  fi

  # Type from the extension.
  case "$file" in
    *.zip) type="ZIP" ;;
    *.tar.gz) type="TAR.GZ" ;;
  esac

  url="$DOWNLOAD_BASE/$file"
  rows+="| $display_version | $php | $public | $type | [$file]($url) |"$'\n'
done

if [ -z "$rows" ]; then
  echo "No package files found in $PACKAGES_DIR" >&2
  exit 1
fi

# Drop the trailing newline so the generated block doesn't leave a blank line
# before the following section.
rows=${rows%$'\n'}

header="| Flarum Version | PHP Version | Public Path | Type   | Archive |"
divider="|----------------|-------------|-------------|--------|---------|"

# Replace the existing table (header row + divider + all following table rows)
# with the freshly generated one, using awk so surrounding prose is preserved.
tmp=$(mktemp)
TABLE="$header"$'\n'"$divider"$'\n'"$rows" awk '
  # Detect the start of the archive table by its header row. Tolerate any
  # cell padding (existing tables pad columns to align them).
  /^\| *Flarum Version *\| *PHP Version *\|/ && !done {
    print ENVIRON["TABLE"]
    intable = 1
    done = 1
    next
  }
  # While inside the old table, skip its rows (lines starting with "|").
  intable {
    if ($0 ~ /^\|/) next
    intable = 0
  }
  { print }
' "$INSTALL_MD" > "$tmp"

mv "$tmp" "$INSTALL_MD"

echo "Updated $INSTALL_MD table for $major_line ($full_version)"

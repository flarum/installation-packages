#!/usr/bin/env bash
#
# Adds the advisories that versions.json ignores for a major line to the
# `audit.ignore` of the composer.json in the current directory, next to those
# the skeleton already lists.
#
# They are ignored only to build and audit the archives: the composer.json
# this changes must never be shipped.
#
# Usage:
#   bin/ignore-advisories.sh 1

set -euo pipefail

MAJOR=${1:?Usage: bin/ignore-advisories.sh <major>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)

advisories=$(jq -c --arg m "$MAJOR" '.[$m].ignore_advisories // {}' "$ROOT/versions.json")
if [[ "$advisories" != "{}" ]]; then
  composer config --json --merge audit.ignore "$advisories" --no-interaction
fi

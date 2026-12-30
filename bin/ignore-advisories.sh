#!/usr/bin/env bash
#
# Makes Composer ignore the advisories versions.json lists for a major line, in
# the current directory. Only for building and auditing: never ship the
# composer.json this changes.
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

#!/usr/bin/env bash
#
# Builds the installation archives (.zip and .tar.gz) of one Flarum release,
# for one bundle, on the PHP version this script runs under.
#
# Usage:
#   FLARUM_VERSION=v2.1.0 \
#   BUNDLE_NAME=no-public-dir \
#   BUNDLE_VALUE=flarum/extension-manager \
#   OUTPUT_DIR=dist \
#   bin/build.sh
#
# FLARUM_VERSION  The flarum/core release to package (v2.1.0, 2.0.0-rc.1).
# BUNDLE_NAME     '' for the default layout, 'no-public-dir' to move the
#                 contents of public/ to the root (for shared hosting).
# BUNDLE_VALUE    Extra packages to require, space separated ('default' for
#                 none). Optional, default flarum/extension-manager.
# OUTPUT_DIR      Where to write the archives. Optional, default dist.
# PHP_VERSION     Optional. When set, the build fails unless the running PHP
#                 is that version, so an archive is never labelled with a PHP
#                 version it was not resolved on.
#
# Writes:
#   $OUTPUT_DIR/flarum-<version>[-<bundle>]-php<X.Y>.zip
#   $OUTPUT_DIR/flarum-<version>[-<bundle>]-php<X.Y>.tar.gz
#   $OUTPUT_DIR/meta/flarum-<version>[-<bundle>]-php<X.Y>.json  (build details)
#   $OUTPUT_DIR/meta/locks/flarum-<version>[-<bundle>]-php<X.Y>/composer.{json,lock}
#     (published with the release, so the refresh workflow can audit the
#     archives without downloading them)
#
# The build fails if Composer resolves a flarum/core other than the requested
# release, or if `composer audit` reports a security advisory for any locked
# package. Advisories that the skeleton's `audit.ignore` or versions.json lists
# don't count.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

: "${FLARUM_VERSION:?FLARUM_VERSION is required (e.g. v2.1.0)}"
BUNDLE_NAME=${BUNDLE_NAME:-}
BUNDLE_VALUE=${BUNDLE_VALUE:-flarum/extension-manager}
OUTPUT_DIR=${OUTPUT_DIR:-dist}

style='\e[47;1;31m'
reset='\e[0;10m'
step() { echo -e "$style - $* $reset"; }

# In-place sed that works with both GNU sed (CI) and BSD sed (macOS).
sed_inplace() {
  local file="${*: -1}"
  sed -i.bak "$@"
  rm -f "$file.bak"
}

# --- Versions ---------------------------------------------------------------

# v2.0.0-rc.1 -> 2.0.0-rc.1
CORE_VERSION=${FLARUM_VERSION#v}
# -> v2.0.0-rc.1, used in file names
FULL_VERSION="v$CORE_VERSION"
# -> 2
MAJOR=${CORE_VERSION%%.*}

# Stability for Composer: the pre-release tag (alpha, beta, rc, dev) or stable.
STABILITY=stable
for tag in alpha beta rc dev; do
  if [[ "$CORE_VERSION" == *"-$tag"* ]]; then
    STABILITY=$tag
    break
  fi
done

PHP_RUNNING=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
if [[ -n "${PHP_VERSION:-}" && "$PHP_VERSION" != "$PHP_RUNNING" ]]; then
  echo "::error::Asked to build for PHP $PHP_VERSION, but php is $PHP_RUNNING."
  exit 1
fi

BUNDLE_SUFFIX=${BUNDLE_NAME:+-$BUNDLE_NAME}
FILE_NAME="flarum-$FULL_VERSION$BUNDLE_SUFFIX-php$PHP_RUNNING"

mkdir -p "$OUTPUT_DIR/meta"
OUTPUT_DIR=$(cd "$OUTPUT_DIR" && pwd)

# The project is built in its own directory, so nothing else in the workspace
# (such as Composer's output) ends up in the archives.
WORKSPACE=$(mktemp -d)
trap 'rm -rf "$WORKSPACE"' EXIT
mkdir "$WORKSPACE/flarum"
cd "$WORKSPACE/flarum"

# --- Install ----------------------------------------------------------------

step "building $FILE_NAME"

# The skeleton: the newest one released at or before the requested version. A
# later skeleton may require a newer core or bundle other extensions. A
# skeleton can carry a fourth version part (v1.8.23.1), hence `.9999` for
# stable releases; pre-release versions cannot take a fourth part. The
# stability is passed with --stability: `^2.0-rc` is not a valid constraint.
if [[ "$STABILITY" == "stable" ]]; then
  SKELETON_MAX_VERSION="$CORE_VERSION.9999"
else
  SKELETON_MAX_VERSION="$CORE_VERSION"
fi
composer create-project "flarum/flarum:^$MAJOR.0 <=$SKELETON_MAX_VERSION" . \
  --no-dev --no-install --no-interaction --stability="$STABILITY" 2>&1 | tee "$WORKSPACE/create-project.log"
SKELETON_VERSION=$(sed -nE 's/^Installing flarum\/flarum \(v?([^)]+)\).*/\1/p' "$WORKSPACE/create-project.log" | head -1)

# The skeleton of a minor release is tagged separately, and can follow the
# core release by some time. Until it exists, the constraint above settles on
# the previous minor's skeleton, which may lack newly bundled extensions:
# fail instead, and build once the skeleton is out.
major_minor() { echo "$1" | cut -d. -f1-2; }
if [[ "$(major_minor "$SKELETON_VERSION")" != "$(major_minor "$CORE_VERSION")" ]]; then
  echo "::error::No flarum/flarum skeleton for $(major_minor "$CORE_VERSION") yet (found $SKELETON_VERSION). Build again once it is published."
  exit 1
fi

if [[ "$BUNDLE_VALUE" != "default" ]]; then
  step "adding bundle packages: $BUNDLE_VALUE"
  packages=()
  for p in $BUNDLE_VALUE; do
    [[ "$p" == *:* ]] && packages+=("$p") || packages+=("$p:*")
  done
  composer require "${packages[@]}" --no-update --no-interaction
fi

composer config prefer-stable true
composer config minimum-stability "$STABILITY"

# The advisories versions.json ignores apply to this build only: the original
# composer.json is put back before packaging.
cp composer.json "$WORKSPACE/composer.json"
"$ROOT/bin/ignore-advisories.sh" "$MAJOR"

# Pin flarum/core with a temporary constraint for this resolution only: the
# shipped composer.json keeps its `^X.0` requirement, so the bundled extension
# manager can still update the forum later.
step "resolving dependencies for flarum/core $CORE_VERSION on PHP $PHP_RUNNING"
composer update --no-dev --no-interaction --with="flarum/core:$CORE_VERSION"

# Refuse to package anything other than the requested release.
locked_version() {
  php -r '
    foreach (json_decode(file_get_contents("composer.lock"), true)["packages"] as $p) {
      if ($p["name"] === $argv[1]) { echo ltrim($p["version"], "v"); }
    }' "$1"
}
INSTALLED_CORE_VERSION=$(locked_version flarum/core)
if [[ "$INSTALLED_CORE_VERSION" != "$CORE_VERSION" ]]; then
  echo "::error::Requested flarum/core $CORE_VERSION but resolved '$INSTALLED_CORE_VERSION'."
  exit 1
fi

# Composer already refuses to install versions with known advisories, unless
# they are ignored. Audit the lock as well, so the build stops if anything
# slips through.
step "auditing locked packages"
composer audit --locked --no-interaction --abandoned=report

mv "$WORKSPACE/composer.json" composer.json

# --- Layout -----------------------------------------------------------------

# The no-public-dir bundle moves the contents of public/ to the root, for hosts
# where the document root cannot be changed, and enables the rules that keep
# the rest of the install out of reach.
if [[ "$BUNDLE_NAME" == "no-public-dir" ]]; then
  step "moving public/ to the root"
  shopt -s dotglob
  mv public/* .
  shopt -u dotglob
  rmdir public

  # __DIR__.'/public' => __DIR__
  sed_inplace "s/__DIR__.'\/public'/__DIR__/g" site.php
  # ../site.php => ./site.php
  sed_inplace 's/\.\.\/site\.php/\.\/site\.php/g' index.php

  # Uncomment the protection rules between the BEGIN/END EXPOSED RESOURCES
  # PROTECTION markers, then drop the markers.
  for conf in .htaccess .nginx.conf; do
    sed_inplace '/# <!-- BEGIN EXPOSED RESOURCES PROTECTION -->/,/# <!-- END EXPOSED RESOURCES PROTECTION -->/ s/# //' "$conf"
    sed_inplace '/<!-- BEGIN EXPOSED RESOURCES PROTECTION -->/d' "$conf"
    sed_inplace '/<!-- END EXPOSED RESOURCES PROTECTION -->/d' "$conf"
  done

  sed_inplace 's/<rule name="Disallow sensitive directories" enabled="false"/<rule name="Disallow sensitive directories" enabled="true"/g' web.config
fi

# Directories 755, files 644, and only the CLI entry points executable.
find . -type d -exec chmod 755 {} +
find . -type f -exec chmod 644 {} +
chmod 755 flarum vendor/bin/*

# --- Archives ---------------------------------------------------------------

step "creating archives"
rm -f "$OUTPUT_DIR/$FILE_NAME.tar.gz" "$OUTPUT_DIR/$FILE_NAME.zip"

# Owned by www-data when extracted as root. GNU tar (CI) and bsdtar (macOS)
# spell the options differently.
if tar --version 2>/dev/null | grep -q 'GNU tar'; then
  owner_opts=(--owner=www-data --group=www-data)
else
  owner_opts=(--uname=www-data --gname=www-data)
fi
shopt -s dotglob
tar -czf "$OUTPUT_DIR/$FILE_NAME.tar.gz" "${owner_opts[@]}" -- *
zip -q -r "$OUTPUT_DIR/$FILE_NAME.zip" -- *
shopt -u dotglob

php -r '
  [$_, $out, $core, $skeleton, $php, $bundle] = $argv;
  $lock = json_decode(file_get_contents("composer.lock"), true);
  file_put_contents($out, json_encode([
    "core" => $core,
    "skeleton" => $skeleton,
    "php" => $php,
    "bundle" => $bundle === "" ? "default" : $bundle,
    "packages" => count($lock["packages"]),
  ], JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES).PHP_EOL);
' "$OUTPUT_DIR/meta/$FILE_NAME.json" "$CORE_VERSION" "$SKELETON_VERSION" "$PHP_RUNNING" "$BUNDLE_NAME"

mkdir -p "$OUTPUT_DIR/meta/locks/$FILE_NAME"
cp composer.json composer.lock "$OUTPUT_DIR/meta/locks/$FILE_NAME/"

step "built $FILE_NAME (core $CORE_VERSION, skeleton $SKELETON_VERSION)"
ls -l "$OUTPUT_DIR/$FILE_NAME".*

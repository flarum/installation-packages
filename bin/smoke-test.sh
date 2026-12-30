#!/usr/bin/env bash
#
# Unpacks an installation archive and checks that it works: the web installer
# loads, Flarum installs from the command line with every bundled extension
# enabled, and the forum and its API then answer.
#
# Usage:
#   bin/smoke-test.sh dist/flarum-v2.1.0-no-public-dir-php8.4.zip
#
# Needs a MySQL (or MariaDB) server. The test creates its own database and
# drops it again; set these to reach the server:
#   DB_HOST      default 127.0.0.1
#   DB_PORT      default 3306
#   DB_USERNAME  default root
#   DB_PASSWORD  default root
#   PORT         port for PHP's built-in web server, default 8080

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

ARCHIVE=${1:?Usage: bin/smoke-test.sh <archive.zip|archive.tar.gz>}
DB_HOST=${DB_HOST:-127.0.0.1}
DB_PORT=${DB_PORT:-3306}
DB_USERNAME=${DB_USERNAME:-root}
DB_PASSWORD=${DB_PASSWORD:-root}
PORT=${PORT:-8080}

ARCHIVE=$(cd "$(dirname "$ARCHIVE")" && pwd)/$(basename "$ARCHIVE")
NAME=$(basename "$ARCHIVE")
BASE_URL="http://127.0.0.1:$PORT"
FORUM_TITLE="Smoke test $(date +%s)"
DB_NAME="smoke_$(date +%s)_$RANDOM"

style='\e[47;1;34m'
reset='\e[0;10m'
step() { echo -e "$style - $* $reset"; }
fail() { echo "::error::$NAME: $*"; exit 1; }

WORK=$(mktemp -d)
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  db_exec "DROP DATABASE IF EXISTS \`$DB_NAME\`" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

db_exec() {
  php -r '
    [$_, $host, $port, $user, $pass, $sql] = $argv;
    $pdo = new PDO("mysql:host=$host;port=$port", $user, $pass);
    $pdo->exec($sql);
  ' "$DB_HOST" "$DB_PORT" "$DB_USERNAME" "$DB_PASSWORD" "$1"
}

# fetch <path> <file>: GET the path, write the body to the file, print the status.
fetch() {
  curl -s -o "$2" -w '%{http_code}' --max-time 60 "$BASE_URL$1"
}

start_server() {
  php -S "127.0.0.1:$PORT" -t "$DOCROOT" > "$WORK/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 50); do
    curl -s -o /dev/null "$BASE_URL/" && return 0
    sleep 0.2
  done
  cat "$WORK/server.log"
  fail "PHP's web server did not start"
}

stop_server() {
  kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=""
}

# --- Unpack -----------------------------------------------------------------

step "unpacking $NAME"
SITE="$WORK/site"
mkdir "$SITE"
case "$ARCHIVE" in
  *.zip) unzip -q "$ARCHIVE" -d "$SITE" ;;
  *.tar.gz) tar -xzf "$ARCHIVE" -C "$SITE" ;;
  *) fail "not a .zip or .tar.gz archive" ;;
esac
cd "$SITE"

# --- Static checks ----------------------------------------------------------

step "checking the layout and permissions"

for f in composer.json composer.lock flarum site.php extend.php vendor/autoload.php storage; do
  [[ -e "$f" ]] || fail "missing $f"
done

for advisory in $(jq -r '.[].ignore_advisories // {} | keys[]' "$ROOT/versions.json"); do
  ! grep -qF "$advisory" composer.json || fail "composer.json ignores $advisory, which only the build may"
done

executables=$(find . -type f -perm -u+x ! -path ./flarum ! -path './vendor/bin/*' | head -5)
[[ -z "$executables" ]] || fail "unexpected executable files: $executables"
[[ -x flarum ]] || fail "flarum is not executable"

if [[ "$NAME" == *-no-public-dir-* ]]; then
  [[ ! -e public ]] || fail "no-public-dir archive still has public/"
  DOCROOT="$SITE"
  grep -q "require './site.php'" index.php || fail "index.php does not require ./site.php"
  grep -q "'public' => __DIR__," site.php || fail "site.php does not point the public path at the root"
  if grep -q 'EXPOSED RESOURCES PROTECTION' .htaccess .nginx.conf; then
    fail "the exposed resources protection markers are still in .htaccess or .nginx.conf"
  fi
  grep -qE '^ *RewriteRule \^vendor/' .htaccess || fail ".htaccess does not block vendor/"
  grep -qE '^location ~\* \^/\(\\.git' .nginx.conf || fail ".nginx.conf does not block sensitive paths"
  grep -q 'name="Disallow sensitive directories" enabled="true"' web.config || fail "web.config does not block sensitive directories"
else
  DOCROOT="$SITE/public"
  [[ -f public/index.php ]] || fail "missing public/index.php"
fi

# --- Web installer ----------------------------------------------------------

step "loading the web installer"
start_server
status=$(fetch / "$WORK/installer.html")
[[ "$status" == 200 ]] || { cat "$WORK/installer.html"; fail "installer page answered $status"; }
grep -q 'Install Flarum' "$WORK/installer.html" || fail "installer page does not show 'Install Flarum'"
stop_server

# --- Install ----------------------------------------------------------------

step "installing with every bundled extension enabled"
db_exec "CREATE DATABASE \`$DB_NAME\`"

EXTENSIONS=$(php -r '
  $installed = json_decode(file_get_contents("vendor/composer/installed.json"), true);
  $ids = [];
  foreach ($installed["packages"] ?? $installed as $p) {
    if (($p["type"] ?? "") === "flarum-extension") {
      [$vendor, $package] = explode("/", $p["name"]);
      $ids[] = $vendor."-".str_replace(["flarum-ext-", "flarum-"], "", $package);
    }
  }
  echo implode(",", $ids);
')
echo "Extensions: $EXTENSIONS"

php -r '
  [$_, $file, $baseUrl, $host, $port, $db, $user, $pass, $title, $extensions] = $argv;
  file_put_contents($file, json_encode([
    "debug" => false,
    "baseUrl" => $baseUrl,
    "databaseConfiguration" => [
      "driver" => "mysql", "host" => $host, "port" => (int) $port,
      "database" => $db, "username" => $user, "password" => $pass, "prefix" => "",
    ],
    "adminUser" => ["username" => "admin", "password" => "smoke-test-password", "email" => "admin@example.com"],
    "settings" => ["forum_title" => $title],
    "extensions" => $extensions,
  ]));
' "$WORK/install.json" "$BASE_URL" "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_USERNAME" "$DB_PASSWORD" "$FORUM_TITLE" "$EXTENSIONS"

php flarum install --file="$WORK/install.json" || fail "php flarum install failed"
php flarum info || fail "php flarum info failed"

# --- Forum ------------------------------------------------------------------

step "loading the forum and the API"
start_server

status=$(fetch / "$WORK/forum.html")
[[ "$status" == 200 ]] || { tail -50 "$WORK/forum.html"; tail -50 storage/logs/*.log 2>/dev/null || true; fail "forum home page answered $status"; }
grep -qF "$FORUM_TITLE" "$WORK/forum.html" || fail "forum home page does not show the forum title"

status=$(fetch /api "$WORK/api.json")
[[ "$status" == 200 ]] || { cat "$WORK/api.json"; fail "API answered $status"; }
php -r '
  $title = json_decode(file_get_contents($argv[1]), true)["data"]["attributes"]["title"] ?? null;
  exit($title === $argv[2] ? 0 : 1);
' "$WORK/api.json" "$FORUM_TITLE" || fail "API does not return the forum title"

# The forum's compiled JavaScript, linked from the home page.
js=$(grep -oE "$BASE_URL/assets/forum[^\"']*\.js" "$WORK/forum.html" | head -1)
[[ -n "$js" ]] || fail "forum home page links no forum JavaScript"
status=$(fetch "${js#"$BASE_URL"}" "$WORK/forum.js")
[[ "$status" == 200 ]] || fail "forum JavaScript answered $status"

stop_server
step "$NAME works"

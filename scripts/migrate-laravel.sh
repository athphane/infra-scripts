#!/usr/bin/env bash
# Export/import an existing Laravel + local MySQL site using a private bundle.
# Usage: sudo ./migrate-laravel.sh export SOURCE_PATH BUNDLE_DIRECTORY [PHP_VERSION]
#        sudo ./migrate-laravel.sh import DOMAIN USER BUNDLE_DIRECTORY [--alias DOMAIN]...
# Run export on the old server and import on the new one. Copy the bundle over
# SSH directly or through your workstation. No SSH keys or DNS are changed.
# Requires the compiled infra binary, rsync, tar, gzip and the installed PHP/MySQL stack. Import
# also needs nginx, Composer, curl and a terminal for mysql-backup.sh's restore
# confirmation. Only fresh destination users/sites/databases are accepted.
# Source .env must name a local MySQL database on port 3306 with a literal key.
# Uses local root socket authentication, like mysql-backup.sh/database.sh.
# Leaves the source live and destination in maintenance mode. A live export is
# a staging copy: freeze writes/workers and export again for final cutover.
# Bundles contain secrets and trusted executable code/SQL; keep them private.
# Failed imports retain their private bundle and any provisioned resources for
# inspection; they are never automatically adopted, retried or rolled back.

source "$(dirname "$0")/common.sh"

usage='Usage: migrate-laravel.sh export SOURCE_PATH BUNDLE_DIRECTORY [PHP_VERSION]; or import DOMAIN USER BUNDLE_DIRECTORY [--alias DOMAIN]...'
[[ $# -ge 3 ]] || fail "$usage"
action=$1
shift
scripts_dir=$(cd -- "$(dirname -- "$0")" && pwd)
helper=$(infra_binary)
pending=''

run_cleanup() {
  [[ -z $pending ]] || rm -rf -- "$pending"
  return 0
}

require_tools() {
  local command
  for command in "$@"; do
    command -v "$command" >/dev/null || fail "Required command not found: $command"
  done
}

if [[ $action == export ]]; then
  [[ $# == 2 || $# == 3 ]] || fail "$usage"
  require_root
  require_tools rsync tar gzip php mysql mysqldump

  source_path=$(realpath -e -- "$1")
  bundle=$(realpath -m -- "$2")
  version=${3:-$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')}
  [[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Invalid PHP version.'
  [[ -d $source_path && -f $source_path/artisan && -f $source_path/vendor/autoload.php ]] ||
    fail 'Source must be an installed Laravel application.'
  [[ ! -e $bundle && ! -L $bundle ]] || fail 'Bundle already exists; choose a new directory.'
  [[ -d ${bundle%/*} ]] || fail 'Bundle parent directory must exist.'
  [[ $bundle != "$source_path" && $bundle != "$source_path/"* ]] ||
    fail 'Place the bundle outside the source application.'

  database=$("$helper" _tool migration source "$source_path/.env")
  validate_name "$database"
  [[ $(mysql --no-defaults --protocol=socket --user=root -NBe 'SELECT @@port;') == 3306 ]] ||
    fail 'Root MySQL socket does not belong to the source port-3306 instance.'
  run_start migrate-laravel "$database" 'action=export' "php_version=$version"
  umask 077
  pending=$(mktemp -d "${bundle%/*}/.migration.XXXXXX")

  install -m 600 "$source_path/.env" "$pending/source.env"
  [[ $("$helper" _tool migration source "$pending/source.env") == "$database" ]] ||
    fail 'Source database settings changed during export; retry with a stable environment.'
  mkdir "$pending/site"
  rsync -a --no-devices --no-specials --chown=root:root \
    --exclude='/.env' --exclude='/tmp/' --exclude='/logs/' \
    --exclude='/bootstrap/cache/***' --exclude='/storage/logs/***' \
    --exclude='/storage/framework/***' --exclude='/public/hot' \
    "$source_path/" "$pending/site/"

  "$helper" _tool migration storage-link "$pending/site"
  tar -czf "$pending/files.tar.gz" -C "$pending/site" .
  rm -rf -- "$pending/site"
  bash "$scripts_dir/mysql-backup.sh" backup "$database" "$pending/database.sql.gz"
  mysql_version=$(mysql --no-defaults --protocol=socket --user=root -NBe 'SELECT VERSION();')
  "$helper" _tool migration seal "$pending" "$version" "$mysql_version" "$(uname -m)"
  "$helper" _tool migration verify "$pending" >/dev/null

  # -n prevents overwriting a bundle created by another process in the meantime.
  mv -T -n -- "$pending" "$bundle"
  [[ ! -e $pending ]] || fail 'Bundle appeared during export; nothing was overwritten.'
  pending=''
  printf '\nPrivate migration bundle: %s\n' "$bundle"
  echo 'Transfer this directory over SSH. It contains the application key, credentials and database.'
  echo 'The source remains live; this is a staging snapshot, not a final cutover.'
  exit 0
fi

[[ $action == import && $# -ge 3 ]] || fail "$usage"
host=$1
owner=$2
bundle=$3
shift 3
validate_domain "$host"
validate_name "$owner"
aliases=()
while (( $# )); do
  [[ $1 == --alias && $# -ge 2 ]] || fail "$usage"
  validate_domain "$2"
  aliases+=(--alias "$2")
  shift 2
done

require_root
[[ -t 0 ]] || fail 'Import requires a terminal for database restore confirmation.'
require_tools tar gzip mysql mysqldump mysqlcheck runuser getent composer curl nginx
bundle=$(realpath -e -- "$bundle")
base=/srv/www/$host
[[ -d $bundle ]] || fail 'Bundle must be a directory.'
[[ ! -e $base && ! -L $base ]] || fail 'Destination site directory already exists.'
! id "$owner" &>/dev/null || fail 'Use a new dedicated site user.'
[[ ! -e /etc/nginx/sites-available/$host && ! -L /etc/nginx/sites-available/$host &&
   ! -e /etc/nginx/sites-enabled/$host && ! -L /etc/nginx/sites-enabled/$host ]] ||
  fail 'Destination nginx site already exists.'

run_start migrate-laravel "$host" 'action=import' "owner=$owner"
umask 077
state_parent=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/migrations
[[ ! -L $state_parent ]] || fail 'Refusing symlinked migration state directory.'
mkdir -p "$state_parent"
[[ -O $state_parent ]] || fail 'Migration state directory must be root-owned.'
chmod 700 "$state_parent"
state=$(mktemp -d "$state_parent/$host.XXXXXX")
printf 'Private recovery files: %s\n' "$state"

# Verify a private copy, then import those exact bytes even if the transfer
# directory is still writable by the administrator who uploaded it.
for file in manifest.json source.env files.tar.gz database.sql.gz; do
  [[ -f $bundle/$file && ! -L $bundle/$file ]] || fail "Missing or symlinked bundle file: $file"
  install -m 600 -- "$bundle/$file" "$state/$file"
done
metadata=$("$helper" _tool migration verify "$state")
read -r database version source_host source_mysql architecture <<< "$metadata"
[[ $host == "$source_host" ]] || fail 'Domain differs from the source APP_URL; domain renames require a separate review.'
[[ $(uname -m) == "$architecture" ]] || fail 'Source/destination architectures differ; rebuild dependencies separately.'
require_tools "php$version" "php-fpm$version"

destination_mysql=$(mysql --no-defaults --protocol=socket --user=root -NBe 'SELECT VERSION();')
[[ $(mysql --no-defaults --protocol=socket --user=root -NBe 'SELECT @@port;') == 3306 ]] ||
  fail 'Destination root MySQL socket must belong to the port-3306 instance.'
[[ $(cut -d. -f1,2 <<< "$destination_mysql") == "$(cut -d. -f1,2 <<< "$source_mysql")" &&
   $destination_mysql != *MariaDB* && $destination_mysql != *Percona* ]] ||
  fail 'Use matching Oracle MySQL major/minor versions for migration.'
existing=$(mysql --no-defaults --protocol=socket --user=root -NB <<SQL
SELECT (SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$database')
     + (SELECT COUNT(*) FROM mysql.user WHERE User='${database}_user');
SQL
)
[[ $existing == 0 && ! -e /root/database-$database.txt ]] || fail 'Destination database, login or credentials already exist.'
nginx -t

bash "$scripts_dir/site.sh" "$host" "$owner" php direct "$version" "${aliases[@]}"
bash "$scripts_dir/database.sh" "$database"
bash "$scripts_dir/mysql-backup.sh" backup "$database" "$state/database-before.sql.gz"

home_directory=$(getent passwd "$owner" | cut -d: -f6)
[[ -n $home_directory && -d $home_directory ]] || fail 'Site user home directory is missing.'
as_site() {
  runuser -u "$owner" -- env -i \
    HOME="$home_directory" USER="$owner" LOGNAME="$owner" \
    PATH=/usr/local/bin:/usr/bin:/bin \
    bash -c 'cd "$1"; shift; umask 027; exec "$@"' bash "$base" "$@"
}

# Never execute application code or extract application files as root.
install -d -m 750 -o "$owner" -g "$owner" \
  "$base/storage" "$base/storage/framework"
"$helper" _tool migration maintenance "$base/storage/framework/down"
chown "$owner:$owner" "$base/storage/framework/down"
as_site tar -xzf - --no-same-owner --no-same-permissions -C "$base" < "$state/files.tar.gz"
"$helper" _tool migration environment "$state/source.env" "/root/database-$database.txt" "$base/.env"
chown "$owner:$owner" "$base/.env"
install -d -m 750 -o "$owner" -g "$owner" \
  "$base/bootstrap/cache" "$base/storage/logs" \
  "$base/storage/framework/cache" \
  "$base/storage/framework/cache/data" "$base/storage/framework/sessions" \
  "$base/storage/framework/views" "$base/storage/app" "$base/storage/app/public"
chmod 750 "$base"
chmod -R g+rX "$base/public" "$base/storage/app/public"

# The maintenance file created before extraction remains in place for restore.
bash "$scripts_dir/mysql-backup.sh" restore "$database" "$state/database.sql.gz"
mysqlcheck --no-defaults --protocol=socket --user=root --check "$database"

composer_binary=$(command -v composer)
as_site "php$version" "$composer_binary" --no-plugins --no-scripts check-platform-reqs --no-dev --no-interaction
as_site "php$version" artisan optimize:clear --no-interaction
as_site "php$version" artisan migrate:status --no-interaction
as_site "php$version" artisan optimize --no-interaction
secret=$("$helper" _tool secret)
printf '%s\n' "$secret" > "$state/preview-secret"
as_site "php$version" artisan down --secret="$secret" --no-interaction > "$state/maintenance.log"

curl --noproxy '*' --max-time 30 -fsS -o /dev/null -c "$state/preview-cookies" \
  -H "Host: $host" "http://127.0.0.1/$secret"
status=$(curl --noproxy '*' --max-time 60 -sS -o "$state/preview.html" \
  -b "$state/preview-cookies" -H "Host: $host" -w '%{http_code}' http://127.0.0.1/)
[[ $status =~ ^[23][0-9][0-9]$ ]] || fail "Staged homepage returned HTTP $status; keep it offline and inspect $state."
public_status=$(curl --noproxy '*' --max-time 30 -sS -o /dev/null \
  -H "Host: $host" -w '%{http_code}' http://127.0.0.1/)
[[ $public_status == 503 ]] || fail 'Destination is not in maintenance mode; inspect it before serving traffic.'

printf '\nMigrated %s to %s as %s (PHP %s).\n' "$host" "$base" "$owner" "$version"
printf 'Database: %s; staged homepage HTTP %s. Recovery bundle: %s\n' "$database" "$status" "$state"
echo 'Source unchanged; destination remains in maintenance mode. Review workers/services, then configure DNS and HTTPS.'
echo 'No migrations, seeders, container startup or queue jobs were executed.'
for compose in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
  if [[ -f $base/$compose ]]; then
    printf 'Container configuration needs separate migration/review: %s/%s\n' "$base" "$compose"
  fi
done

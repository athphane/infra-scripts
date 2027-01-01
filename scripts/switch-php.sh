#!/usr/bin/env bash
# Switch one managed Laravel site between installed PHP versions.
# Usage: sudo ./scripts/switch-php.sh DOMAIN PHP_VERSION [HEALTH_PATH]

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/nginx-sites.sh"

require_root
[[ $# == 2 || $# == 3 ]] || fail 'Usage: switch-php.sh DOMAIN PHP_VERSION [HEALTH_PATH]'
domain=$1
target=$2
health=${3:-/}
validate_domain "$domain"
[[ $target =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Expected PHP major.minor.'
[[ $health =~ ^/[a-zA-Z0-9_./-]*$ ]] || fail 'Expected a local health path such as /up.'
run_start switch-php "$domain" "php_version=$target"

# FPM reloads read all pools. Serialize switches even across different sites.
exec {switch_lock}>"$run_directory/switch-php.lock"
flock -n "$switch_lock" || fail 'Another PHP switch is running.'

project=/srv/www/$domain
config=/etc/nginx/sites-available/$domain
[[ -f $config && ! -L $config && /etc/nginx/sites-enabled/$domain -ef $config ]] ||
  fail 'Expected an enabled site under its primary domain.'
names=$(nginx_site_names "$config")
grep -Fxq "$domain" <<< "$names" || fail 'Domain missing from nginx configuration.'
[[ -d $project && ! -L $project && -f $project/artisan && -f $project/vendor/autoload.php &&
   -f $project/composer.json && -f $project/composer.lock ]] || fail 'Expected a deployed Laravel application.'
owner=$(stat -c %U "$project")
validate_name "$owner"
uid=$(id -u "$owner")
[[ $uid != 0 ]] || fail 'A dedicated non-root site owner is required.'
exec {site_lock}<"$project"
flock -n "$site_lock" || fail 'A deployment is running.'

socket=/run/php/infra-$owner.sock
[[ $(awk '$1=="root" {print $2}' "$config" | sort -u) == "$project/public;" &&
   $(awk '$1=="fastcgi_pass" {print $2}' "$config" | sort -u) == "unix:$socket;" ]] ||
  fail 'Unexpected nginx root or PHP socket.'
for other in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [[ -f $other && ! $other -ef $config ]] || continue
  if grep -Fq "unix:$socket;" "$other"; then
    fail "Another nginx site uses this socket: $other"
  fi
done

shopt -s nullglob
pools=(/etc/php/*/fpm/pool.d/infra-"$owner".conf)
(( ${#pools[@]} == 1 )) || fail 'Expected exactly one managed pool.'
pool=${pools[0]}
current=${pool#/etc/php/}
current=${current%%/*}
[[ $current =~ ^[0-9]+\.[0-9]+$ && -f $pool && ! -L $pool && -O $pool ]] ||
  fail 'Expected a regular root-owned PHP pool.'
for setting in "[$owner]" "user = $owner" "listen = $socket" "php_admin_value[open_basedir] = $project/"; do
  grep -Fxq "$setting" "$pool" || fail "Unexpected pool configuration in $pool."
done
[[ $(grep -c '^\[' "$pool") == 1 ]] || fail 'Refusing a shared pool file.'
if [[ $current == "$target" ]]; then
  echo "$domain already uses PHP $target."
  exit 0
fi

destination=/etc/php/$target/fpm/pool.d/infra-$owner.conf
php=/usr/bin/php$target
[[ -d ${destination%/*} && -x $php && -f /etc/php/$target/fpm/php.ini ]] ||
  fail "Install PHP $target CLI and FPM first."
for version in "$current" "$target"; do
  systemctl is-active --quiet "php$version-fpm" || fail "PHP $version FPM must be running."
  "php-fpm$version" -t
done
systemctl is-enabled --quiet "php$target-fpm" || fail 'Enable the target FPM service first.'
nginx -t

echo "Checking $domain with PHP $target (currently $current)..."
composer=$(command -v composer) || fail 'Composer is required.'
home=$(getent passwd "$owner" | cut -d: -f6)
worker_dir=/etc/supervisor/conf.d
worker_files=("$worker_dir"/infra-laravel-"$owner"-*.conf)

# Run project code only under the site account. Check both CLI and FPM ini sets.
(
  cd "$project"
  runuser -u "$owner" -- env -i HOME="$home" PATH=/usr/local/bin:/usr/bin:/bin \
    bash -eu -c '
      "$1" "$2" --no-plugins --no-scripts --no-interaction check-platform-reqs --no-dev
      "$1" artisan --version
      if (( $4 )); then
        "$1" -r "exit(extension_loaded(\"pcntl\") && extension_loaded(\"posix\") ? 0 : 1);" ||
          { echo "Queue workers require pcntl and posix." >&2; exit 1; }
      fi
      export PHP_INI_SCAN_DIR="/etc/php/$3/fpm/conf.d"
      "$1" -c "/etc/php/$3/fpm/php.ini" "$2" --no-plugins --no-scripts --no-interaction check-platform-reqs --no-dev
    ' bash "$php" "$composer" "$target" "${#worker_files[@]}"
)

url=http://$domain
port=80
if grep -Eq '^[[:space:]]*listen[[:space:]]+127\.0\.0\.1:8080;' "$config"; then
  url=http://$domain:8080
  port=8080
elif grep -Eq '^[[:space:]]*ssl_certificate[[:space:]]' "$config"; then
  url=https://$domain
  port=443
fi

check_site() {
  local status
  status=$(curl -q --silent --show-error --noproxy '*' --max-time 10 --output /dev/null \
    --resolve "$domain:$port:127.0.0.1" --write-out '%{http_code}' "$url$health") || return 1
  echo "$url$health returned HTTP $status"
  [[ $status =~ ^[23][0-9][0-9]$ ]]
}

# A reload is asynchronous. Wait for the previous master to release the
# socket before asking the other master to bind the same path.
wait_listener() {
  local expected=$1 attempt count
  for ((attempt = 0; attempt < 100; attempt++)); do
    count=$(awk -v path="$socket" '$4=="00010000" && $8==path {n++} END {print n+0}' /proc/net/unix) || return 1
    [[ $count == "$expected" ]] && return 0
    sleep 0.1
  done
  echo "Timed out waiting for $expected listener(s) on $socket." >&2
  return 1
}

wait_listener 1
check_site || fail 'The health check must pass before switching.'
umask 077
backup=$(mktemp -d "${run_directory%/runs}/switch-php-$domain.XXXXXX")
echo "Configuration backup: $backup"
cp -p "$pool" "$backup/pool-$current.conf"

supervisor() {
  supervisorctl -c /etc/supervisor/supervisord.conf "$@"
}

workers_ready() {
  local program=$1 status expected
  expected=$(sed -n 's/^numprocs=//p' "$worker_dir/$program.conf")
  status=$(supervisor status "$program:*") || return 1
  awk -v expected="$expected" '$2!="RUNNING" {bad=1} END {exit bad || NR!=expected || !NR}' <<< "$status"
}

wait_workers() {
  local program attempt
  for program in "${programs[@]}"; do
    for ((attempt = 0; attempt < 10; attempt++)); do
      if workers_ready "$program"; then
        break
      fi
      sleep 1
    done
    if (( attempt == 10 )); then
      echo "Worker did not recover: $program" >&2
      return 1
    fi
  done
}

programs=()
for file in "${worker_files[@]}"; do
  program=${file##*/}
  program=${program%.conf}
  name=${program#infra-laravel-"$owner"-}
  validate_name "$name"
  [[ -f $file && ! -L $file && -O $file &&
     $(head -n1 "$file") == "# Managed by infra-scripts laravel-worker: $owner/$name" &&
     $(grep '^directory=' "$file") == "directory=$project" &&
     $(grep '^user=' "$file") == "user=$owner" &&
     $(grep '^command=' "$file") == "command=/usr/bin/php$current $project/artisan queue:work "* ]] ||
    fail "Unexpected worker configuration: $file"
  workers_ready "$program" || fail "All workers must be running before switching: $program"
  cp -p "$file" "$backup/$program.conf"
  programs+=("$program")
done

agent=infra-nightwatch-$owner
file=$worker_dir/$agent.conf
if [[ -e $file || -L $file ]]; then
  [[ -f $file && ! -L $file && -O $file &&
     $(head -n1 "$file") == "# Managed by infra-scripts laravel-nightwatch: $owner" &&
     $(grep '^directory=' "$file") == "directory=$project" &&
     $(grep '^user=' "$file") == "user=$owner" &&
     $(grep '^command=' "$file") == "command=/usr/bin/php$current $project/artisan nightwatch:agent --listen-on=127.0.0.1:"* ]] ||
    fail "Unexpected Nightwatch configuration: $file"
  workers_ready "$agent" || fail 'Start Nightwatch before switching PHP.'
  cp -p "$file" "$backup/$agent.conf"
  programs+=("$agent")
fi

cron_change=false
if command -v crontab >/dev/null; then
  if ! LC_ALL=C crontab -u "$owner" -l > "$backup/cron" 2> "$backup/cron-error"; then
    [[ $(cat "$backup/cron-error") == "no crontab for $owner" ]] || fail 'Cannot inspect crontab.'
  elif grep -Fq 'infra-scripts laravel-scheduler' "$backup/cron"; then
    awk -v project="$project" -v old="/usr/bin/php$current" -v new="$php" '
      $0=="# BEGIN infra-scripts laravel-scheduler" {begin=NR; blocks++}
      $0=="# END infra-scripts laravel-scheduler" {end=NR; ends++}
      begin && NR==begin+1 {
        prefix="* * * * * cd \047" project "\047 && " old " artisan schedule:run "
        if (index($0, prefix)!=1) exit 1
        sub(/\/usr\/bin\/php[0-9]+\.[0-9]+ /, new " ")
      }
      {print}
      END {if (blocks!=1 || ends!=1 || end!=begin+2) exit 1}
    ' "$backup/cron" > "$backup/cron-new" || fail 'Unexpected managed scheduler block.'
    cron_change=true
  fi
fi

rollback=true
released=false
activated=false
workers_changed=false
cron_changed=false

run_cleanup() {
  [[ $rollback == true ]] || return 0
  echo "Restoring PHP $current from $backup..." >&2
  local failed=false program
  if [[ $cron_changed == true ]]; then
    crontab -u "$owner" "$backup/cron" || failed=true
  fi
  if [[ $workers_changed == true ]]; then
    for program in "${programs[@]}"; do
      cp -p "$backup/$program.conf" "$worker_dir/$program.conf" || failed=true
    done
    supervisor reread || failed=true
    supervisor update "${programs[@]}" || failed=true
    wait_workers || failed=true
  fi
  rm -f "$destination" || failed=true
  if [[ $activated == true ]]; then
    systemctl reload "php$target-fpm" || failed=true
    wait_listener 0 || failed=true
  fi
  if [[ ! -f $pool ]]; then
    cp -p "$backup/pool-$current.conf" "$pool" || failed=true
  fi
  if [[ $released == true ]]; then
    systemctl reload "php$current-fpm" || failed=true
    wait_listener 1 || failed=true
    check_site || failed=true
  fi
  if [[ $failed == true ]]; then
    echo "Rollback incomplete. Inspect services and $backup immediately." >&2
    return 1
  fi
  echo "Restored PHP $current." >&2
}

cp -p "$pool" "$destination"
"php-fpm$target" -t
rm "$pool"
"php-fpm$current" -t
released=true
systemctl reload "php$current-fpm"
wait_listener 0
activated=true
systemctl reload "php$target-fpm"
wait_listener 1
check_site || fail 'New PHP health check failed.'

if (( ${#programs[@]} )); then
  workers_changed=true
  for program in "${programs[@]}"; do
    sed -i "s|^command=/usr/bin/php[0-9]*\.[0-9]* |command=$php |" "$worker_dir/$program.conf"
  done
  supervisor reread
  supervisor update "${programs[@]}"
  wait_workers
fi
if [[ $cron_change == true ]]; then
  crontab -u "$owner" -l | cmp -s - "$backup/cron" || fail 'Crontab changed during switch.'
  cron_changed=true
  crontab -u "$owner" "$backup/cron-new"
fi

rollback=false
echo "$domain now uses PHP $target. Check external deployment pins and unmanaged services."

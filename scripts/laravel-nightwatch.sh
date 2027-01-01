#!/usr/bin/env bash
# Install one supervised Nightwatch agent for a managed Laravel site.
script_directory=$(cd -- "$(dirname "$0")" && pwd -P)
source "$(dirname "$0")/common.sh"

require_root
[[ $# == 3 ]] || fail 'Usage: laravel-nightwatch.sh USER DOMAIN PHP_VERSION'
owner=$1
domain=$2
version=$3
validate_name "$owner"
validate_domain "$domain"
[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Expected PHP major.minor.'

project=/srv/www/$domain
php=/usr/bin/php$version
program=infra-nightwatch-$owner
directory=/etc/supervisor/conf.d
config=$directory/$program.conf
home=$(getent passwd "$owner" | cut -d: -f6)
[[ $(id -u "$owner") != 0 && $(stat -c %U "$project") == "$owner" && ! -L $project ]] ||
  fail 'Expected a dedicated non-root site owner.'
[[ -x $php && -f $project/artisan && -f $project/vendor/laravel/nightwatch/composer.json ]] ||
  fail 'Check PHP and install laravel/nightwatch as a production dependency first.'
[[ -d $directory && ! -L $directory ]] && systemctl is-active --quiet supervisor ||
  fail 'Install and start Supervisor first.'

run_start laravel-nightwatch "$domain" "php_version=$version"
exec {site_lock}<"$project"
flock -n "$site_lock" || fail 'A deployment or PHP switch is running.'
exec {agent_lock}<"$directory"
flock -n "$agent_lock" || fail 'Another installation is running.'
[[ ! -e $config && ! -L $config ]] || fail "Configuration already exists: $config"

# Reserve the endpoints of stopped managed agents too.
reserved=()
for file in "$directory"/infra-nightwatch-*.conf; do
  [[ -f $file ]] || continue
  endpoint=$(sed -n 's/^command=.* --listen-on=127\.0\.0\.1:\([0-9]*\)$/\1/p' "$file")
  [[ $endpoint =~ ^[0-9]+$ ]] || fail "Check the agent configuration in $file"
  reserved+=("$endpoint")
done

as_site() {
  runuser -u "$owner" -- env -i HOME="$home" USER="$owner" LOGNAME="$owner" \
    PATH=/usr/local/bin:/usr/bin:/bin "$php" "$@"
}

cd "$project"
helper=$script_directory/lib/nightwatch-preflight.php
port=$(as_site /dev/stdin "${reserved[@]}" < "$helper")
[[ $port =~ ^[1-9][0-9]{3,4}$ ]] && (( port >= 1024 && port <= 65535 )) ||
  fail 'Invalid agent port.'
if [[ -f bootstrap/cache/config.php ]]; then
  as_site artisan config:cache --no-interaction
fi
as_site /dev/stdin --verify "$port" < "$helper"

supervisor() {
  supervisorctl -c /etc/supervisor/supervisord.conf "$@"
}

candidate=$(mktemp "$directory/.nightwatch.XXXXXX")
run_cleanup() {
  rm -f -- "$candidate"
}
cat > "$candidate" <<CONF
# Managed by infra-scripts laravel-nightwatch: $owner
[program:$program]
directory=$project
user=$owner
command=$php $project/artisan nightwatch:agent --listen-on=127.0.0.1:$port
numprocs=1
autostart=true
autorestart=true
redirect_stderr=true
stdout_logfile=/var/log/supervisor/$program.log
CONF
chmod 644 "$candidate"
mv -T "$candidate" "$config"
if ! supervisor reread; then
  rm -f "$config"
  fail 'Supervisor rejected the configuration.'
fi
supervisor update "$program"
for ((attempt = 0; attempt < 10; attempt++)); do
  if supervisor status "$program" | grep -q ' RUNNING ' && as_site artisan nightwatch:status --no-interaction; then
    exit 0
  fi
  sleep 1
done
fail "Check /var/log/supervisor/$program.log and the Nightwatch token. Configuration retained."

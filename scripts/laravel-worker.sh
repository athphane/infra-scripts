#!/usr/bin/env bash
# Configure a standalone Laravel queue:work group in Ubuntu's Supervisor.
# Usage: sudo ./laravel-worker.sh USER /absolute/app/path PHP_VERSION CONNECTION
#   [--name NAME] [--queue HIGH,DEFAULT] [--processes N] [--timeout SECONDS]
#   [--stopwaitsecs SECONDS] [--tries N] [--sleep SECONDS] [--backoff SECONDS]
#   [--max-time SECONDS] [--memory MB] [--visibility-timeout SECONDS]
#
# Requires installed/running Supervisor (install-supervisor.sh), a non-root site
# user, configured Laravel with dependencies and /usr/bin/phpVERSION with pcntl
# and posix. Bootstraps Laravel as that user to validate effective queue settings.
# Supports database, redis, beanstalkd and SQS. Starts processing real jobs.
# SQS requires the actual AWS visibility timeout; no AWS settings are changed.
#
# Optional: never called by bootstrap, migration or stack setup. One managed
# Supervisor group per USER/NAME; reruns update only that group. Changed groups
# are gracefully stopped/restarted. No Supervisor daemon restart or update all.
# Refuses unowned config files; backs up changes outside the checkout. Restores
# the config if reread fails. Later apply/health failures retain config/backups
# for diagnosis; processed jobs cannot be rolled back. Existing Horizon, systemd
# workers and differently named Supervisor workers must be reconciled manually.

source "$(dirname "$0")/common.sh"

usage='Usage: laravel-worker.sh USER /absolute/app/path PHP_VERSION CONNECTION [--name NAME] [--queue QUEUES] [--processes N] [--timeout SECONDS] [--stopwaitsecs SECONDS] [--tries N] [--sleep SECONDS] [--backoff SECONDS] [--max-time SECONDS] [--memory MB] [--visibility-timeout SECONDS]'
[[ $# -ge 4 ]] || fail "$usage"

owner=$1
project=$2
version=$3
connection=$4
shift 4

name=default
queues=''
processes=1
timeout=60
stopwaitsecs=3600
tries=3
sleep_seconds=3
backoff=0
max_time=3600
memory=128
visibility_timeout=''

while (( $# > 0 )); do
  [[ $# -ge 2 ]] || fail "$usage"
  case $1 in
    --name) name=$2 ;;
    --queue) queues=$2 ;;
    --processes) processes=$2 ;;
    --timeout) timeout=$2 ;;
    --stopwaitsecs) stopwaitsecs=$2 ;;
    --tries) tries=$2 ;;
    --sleep) sleep_seconds=$2 ;;
    --backoff) backoff=$2 ;;
    --max-time) max_time=$2 ;;
    --memory) memory=$2 ;;
    --visibility-timeout) visibility_timeout=$2 ;;
    *) fail "$usage" ;;
  esac
  shift 2
done

validate_name "$owner"
validate_name "$name"
[[ $project =~ ^/[A-Za-z0-9/_.-]+$ ]] ||
  fail 'Use an absolute app path with only letters, digits, slash, dot, underscore or hyphen.'
[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'PHP version must be major.minor, such as 8.4.'
[[ $connection =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] ||
  fail 'Use a queue connection name from config/queue.php (letters, digits, underscores or hyphens).'
queue_pattern='^[A-Za-z0-9_{][A-Za-z0-9_.{}:-]*(,[A-Za-z0-9_{][A-Za-z0-9_.{}:-]*)*$'
[[ -z $queues || $queues =~ $queue_pattern ]] ||
  fail 'Use comma-separated queue names containing letters, digits, underscores, dots, braces, colons or hyphens.'

for value in "$processes" "$timeout" "$stopwaitsecs" "$max_time" "$memory"; do
  [[ $value =~ ^[1-9][0-9]*$ && ${#value} -le 9 ]] ||
    fail 'Process count, timeout, stopwaitsecs, max-time and memory must be positive integers (up to nine digits).'
done
for value in "$tries" "$sleep_seconds" "$backoff"; do
  [[ $value =~ ^(0|[1-9][0-9]*)$ && ${#value} -le 9 ]] ||
    fail 'Tries, sleep and backoff must be nonnegative integers (up to nine digits).'
done
if [[ -n $visibility_timeout ]]; then
  [[ $visibility_timeout =~ ^[1-9][0-9]*$ && ${#visibility_timeout} -le 9 ]] ||
    fail 'SQS visibility timeout must be a positive integer (up to nine digits).'
fi
(( stopwaitsecs > timeout )) || fail 'stopwaitsecs must exceed the worker timeout and your longest job duration.'
require_root

for command in supervisorctl runuser systemctl getent id mktemp install; do
  command -v "$command" >/dev/null || fail "Required command not found: $command (install-supervisor.sh installs Supervisor)."
done

owner_uid=$(id -u -- "$owner") || fail "Site user does not exist: $owner"
[[ $owner_uid != 0 ]] || fail 'Queue workers must run as a non-root site user.'
home_directory=$(getent passwd "$owner" | cut -d: -f6)
[[ $home_directory =~ ^/[A-Za-z0-9/_.-]+$ && -d $home_directory ]] ||
  fail 'Site user needs an existing home directory with a simple absolute path.'
[[ -f $project/artisan && -f $project/composer.json && -f $project/bootstrap/app.php ]] ||
  fail 'App path must contain artisan, composer.json and bootstrap/app.php.'
php_binary=/usr/bin/php$version
[[ -x $php_binary ]] || fail "Required PHP CLI not found: $php_binary"

supervisor_config=/etc/supervisor/supervisord.conf
config_directory=/etc/supervisor/conf.d
program=infra-laravel-$owner-$name
log_parent=/var/log/supervisor
log_directory=$log_parent/$program
config=$config_directory/$program.conf
marker="# Managed by infra-scripts laravel-worker: $owner/$name"

[[ -f $supervisor_config && -d $config_directory && ! -L $config_directory ]] ||
  fail 'Expected Ubuntu Supervisor configuration is missing or symlinked. Run install-supervisor.sh first.'
[[ ! -L $config ]] || fail 'Refusing symlinked worker configuration.'
if [[ -e $config ]]; then
  [[ -f $config && $(head -n 1 "$config") == "$marker" ]] ||
    fail "Refusing to replace unmanaged configuration: $config"
fi
systemctl is-active --quiet supervisor || fail 'Supervisor must already be running. Run install-supervisor.sh first.'

run_start laravel-worker "$owner-$name" \
  "project=$project" "php_version=$version" "connection=$connection" \
  "queues=$queues" "processes=$processes" "timeout=$timeout" "stopwaitsecs=$stopwaitsecs" \
  "tries=$tries" "sleep=$sleep_seconds" "backoff=$backoff" "max_time=$max_time" \
  "memory=$memory" "visibility_timeout=$visibility_timeout"

# Match the worker's identity/environment, including cached Laravel config.
runuser -u "$owner" -- env -i \
  HOME="$home_directory" USER="$owner" LOGNAME="$owner" \
  PATH=/usr/local/bin:/usr/bin:/bin \
  "$php_binary" /dev/stdin "$project" "$connection" "$timeout" "$visibility_timeout" \
  < "$(dirname "$0")/lib/laravel-worker-preflight.php"

umask 077
candidate=$(mktemp "$config_directory/.laravel-worker.XXXXXX")

run_cleanup() {
  rm -f -- "$candidate"
}

command="$php_binary $project/artisan queue:work $connection"
[[ -z $queues ]] || command+=" --queue=$queues"
command+=" --sleep=$sleep_seconds --tries=$tries --timeout=$timeout"
command+=" --backoff=$backoff --max-time=$max_time --memory=$memory"

cat > "$candidate" <<CONF
$marker
[program:$program]
process_name=%(program_name)s_%(process_num)02d
directory=$project
command=$command
user=$owner
environment=HOME="$home_directory",USER="$owner",LOGNAME="$owner",PATH="/usr/local/bin:/usr/bin:/bin"
umask=027
numprocs=$processes
autostart=true
autorestart=true
startsecs=1
startretries=3
stopsignal=TERM
stopasgroup=true
killasgroup=true
stopwaitsecs=$stopwaitsecs
redirect_stderr=true
stdout_logfile=$log_directory/$program-%(process_num)02d.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=5
CONF

changed=true
backup=''
if [[ -f $config ]] && cmp -s "$config" "$candidate"; then
  changed=false
else
  if [[ -f $config ]]; then
    backup_directory=${run_directory%/runs}/backups
    [[ ! -L $backup_directory ]] || fail 'Refusing symlinked backup directory.'
    mkdir -p -- "$backup_directory"
    [[ -d $backup_directory && -O $backup_directory ]] || fail 'Backup directory must be root-owned.'
    chmod 700 "$backup_directory"
    backup=$(mktemp "$backup_directory/$program.conf.XXXXXX")
    cp -- "$config" "$backup"
    printf 'Previous worker configuration saved (mode 600): %s\n' "$backup"
  fi

  [[ -d $log_parent && ! -L $log_parent && -O $log_parent ]] ||
    fail 'Expected root-owned Supervisor log directory is missing or symlinked.'
  [[ ! -L $log_directory ]] || fail 'Refusing symlinked worker log directory.'
  if [[ -e $log_directory ]]; then
    [[ -d $log_directory && -O $log_directory ]] || fail 'Worker log directory must be root-owned.'
  fi
  install -d -o root -g root -m 700 "$log_directory"
  chown root:root "$candidate"
  chmod 644 "$candidate"
  mv -f -- "$candidate" "$config"
fi

# reread validates the full included configuration without restarting programs.
if ! supervisorctl -c "$supervisor_config" reread; then
  if [[ $changed == true ]]; then
    if [[ -n $backup ]]; then
      install -o root -g root -m 644 "$backup" "$config"
    else
      rm -f -- "$config"
    fi
    supervisorctl -c "$supervisor_config" reread || true
  fi
  fail 'Supervisor rejected the configuration; the previous worker config was restored.'
fi

supervisorctl -c "$supervisor_config" update "$program" ||
  fail "Supervisor update failed for $program. Config and backup retained; inspect Supervisor logs."

# Autostarted workers may briefly be STARTING after update. Never restart other
# groups, or silently start a group an administrator intentionally stopped.
for (( attempt = 0; attempt < 10; attempt++ )); do
  if status=$(supervisorctl -c "$supervisor_config" status "$program:*"); then
    if awk -v expected="$processes" '
      NF {count++; if ($2 != "RUNNING") bad=1}
      END {exit bad || count != expected}
    ' <<< "$status"; then
      printf '%s\n' "$status"
      printf 'Laravel queue workers ready: %s. Logs: %s/%s-*.log\n' \
        "$program" "$log_directory" "$program"
      exit 0
    fi
  fi
  if [[ $status == *FATAL* || $status == *BACKOFF* || $status == *STOPPED* || $status == *EXITED* ]]; then
    break
  fi
  sleep 1
done

printf '%s\n' "$status" >&2
fail "Worker group is not healthy: $program. Inspect its logs and supervisorctl status; config retained."

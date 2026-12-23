#!/usr/bin/env bash
# Install Laravel's minute-by-minute scheduler in an isolated site user's crontab.
# Usage: sudo ./laravel-scheduler.sh USER /absolute/app/path PHP_VERSION
# Requires an existing non-root site user, deployed Laravel dependencies,
# /usr/bin/phpVERSION, crontab, runuser and an active Ubuntu cron daemon.
# Installs no packages and never executes Artisan during setup.
#
# Standalone and optional: not called by laravel.sh, setup.sh or migration.
# Manages one marked scheduler block per user; reruns update that block while
# preserving other cron entries. Unmanaged scheduler entries are refused.
# Changed crontabs are backed up under /var/lib/infra-scripts/backups (mode 600).
# Existing systemd schedulers or system-wide cron jobs must be disabled manually
# before using this script; it only inspects the selected user's crontab.

source "$(dirname "$0")/common.sh"

[[ $# == 3 ]] || fail 'Usage: laravel-scheduler.sh USER /absolute/app/path PHP_VERSION'

owner=$1
project=$2
version=$3

validate_name "$owner"
# Restrict paths to characters that have no special meaning to cron or its shell.
[[ $project =~ ^/[A-Za-z0-9/_.-]+$ ]] ||
  fail 'Use an absolute app path containing only letters, digits, slash, dot, underscore or hyphen.'
[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'PHP version must be major.minor, such as 8.4.'
require_root

for command in logger crontab runuser systemctl id mktemp cmp; do
  command -v "$command" >/dev/null || fail "Required command not found: $command"
done

owner_uid=$(id -u -- "$owner") || fail "Site user does not exist: $owner"
[[ $owner_uid != 0 ]] || fail 'The Laravel scheduler must run as a non-root site user.'
[[ -d $project && -f $project/artisan && -f $project/composer.json ]] ||
  fail 'App path must contain artisan and composer.json.'

php_binary=/usr/bin/php$version
[[ -x $php_binary ]] || fail "Required PHP CLI not found: $php_binary"
runuser -u "$owner" -- /bin/sh -c \
  'cd "$1" && test -r artisan && test -r vendor/autoload.php && test -x "$2"' \
  sh "$project" "$php_binary" ||
  fail 'Site user must be able to access the app, installed Composer dependencies and PHP CLI.'
systemctl is-active --quiet cron || fail 'The cron daemon must already be running (cron.service).'

run_start laravel-scheduler "$owner" "project=$project" "php_version=$version"
umask 077
temporary_directory=$(mktemp -d "$run_directory/.laravel-scheduler.XXXXXX")

run_cleanup() {
  rm -rf -- "$temporary_directory"
}

existing=$temporary_directory/existing
candidate=$temporary_directory/candidate
errors=$temporary_directory/errors

# A missing crontab is expected on a fresh site; other read errors must never
# be treated as an empty table, which could overwrite existing jobs.
if LC_ALL=C crontab -u "$owner" -l > "$existing" 2> "$errors"; then
  :
else
  read_status=$?
  if [[ $read_status != 1 || $(cat "$errors") != "no crontab for $owner" ]]; then
    cat "$errors" >&2
    fail 'Unable to read the existing crontab; nothing was installed.'
  fi
  : > "$existing"
fi

begin_marker='# BEGIN infra-scripts laravel-scheduler'
end_marker='# END infra-scripts laravel-scheduler'
inside_block=false
found_block=false

while IFS= read -r line || [[ -n $line ]]; do
  case $line in
    "$begin_marker")
      [[ $found_block == false ]] || fail 'Duplicate or nested scheduler markers; inspect the crontab.'
      found_block=true
      inside_block=true
      ;;
    "$end_marker")
      [[ $inside_block == true ]] || fail 'Unmatched scheduler marker; inspect the crontab.'
      inside_block=false
      ;;
    *)
      [[ $inside_block == false ]] || continue
      if [[ ! $line =~ ^[[:space:]]*(#|$) && $line =~ schedule:(run|work) ]]; then
        fail 'An unmanaged Laravel scheduler entry already exists; reconcile it before installing.'
      fi
      printf '%s\n' "$line"
      ;;
  esac
done < "$existing" > "$candidate"

[[ $inside_block == false ]] || fail 'Unclosed scheduler marker; inspect the crontab.'

{
  printf '%s\n' "$begin_marker"
  printf "* * * * * cd '%s' && %s artisan schedule:run >> /dev/null 2>&1" \
    "$project" "$php_binary"
  # Keep application output private and preserve the scheduler's exit status.
  printf '; result=$?; /usr/bin/logger -t infra-scheduler -- "%s exit=$result"; exit "$result"\n' "$project"
  printf '%s\n' "$end_marker"
} >> "$candidate"

if cmp -s "$existing" "$candidate"; then
  printf 'Laravel scheduler is already configured for %s.\n' "$owner"
  exit 0
fi

backup_directory=${run_directory%/runs}/backups
[[ ! -L $backup_directory ]] || fail 'Refusing symlinked backup directory.'
mkdir -p -- "$backup_directory"
[[ -d $backup_directory && -O $backup_directory ]] || fail 'Backup directory must be root-owned.'
chmod 700 "$backup_directory"
backup=$(mktemp "$backup_directory/crontab-$owner-before-scheduler.XXXXXX")
cp -- "$existing" "$backup"
printf 'Previous crontab saved (mode 600): %s\n' "$backup"

crontab -u "$owner" "$candidate"
printf 'Laravel scheduler installed for %s: %s (PHP %s), every minute.\n' \
  "$owner" "$project" "$version"

#!/usr/bin/env bash
# Move one application's MySQL database between servers using a .sql.gz file.
# Usage:
#   sudo ./mysql-backup.sh backup NAME /absolute/path/backup.sql.gz
#   sudo ./mysql-backup.sh restore NAME /absolute/path/backup.sql.gz [--replace]
# Either action accepts --defaults-file /absolute/path/client.cnf for MySQL auth.
# Default: local root socket authentication, without changing any passwords.
# Requires Bash, MySQL 8.0/8.4 clients/server, gzip, coreutils and common.sh.
#
# Backup includes tables/data, views, triggers, routines and events, but not
# accounts/grants, GTIDs or tablespace administration. Only InnoDB base tables
# are supported for a consistent single-transaction snapshot. Stop DDL/schema
# changes during backup; stop all app/worker writes for the final cutover.
# Dumps retain DEFINER clauses and explicit schema references; review those
# objects when transferring between accounts or database names.
#
# Restore requires an existing database (use database.sh first), validates a
# private copy of the gzip file, and requires typing the destination's name.
# Nonempty databases require --replace, which saves a safety backup before
# DROP/CREATE. Database-level account grants survive; passwords are untouched.
# SQL runs with the selected MySQL account's privileges: use trusted dumps only.
# Import is not transactional. Failure retains partial data and the safety
# backup, reports failure, and never automatically puts the app back online.
#
# Output files are mode 600 and never overwritten. Complete backups remain
# after errors; temporary files are removed through run_cleanup. Run summaries
# use runs/mysql-backup-NAME.json; backup and restore share the same target lock.

source "$(dirname "$0")/common.sh"

usage='Usage: mysql-backup.sh backup|restore NAME FILE.sql.gz [--replace] [--defaults-file /path/client.cnf]'
[[ $# -ge 3 ]] || fail "$usage"

action=$1
database_name=$2
archive=$3
shift 3

[[ $action == backup || $action == restore ]] || fail "$usage"
validate_name "$database_name"
case $database_name in
  mysql|sys|information_schema|performance_schema) fail 'System databases cannot be transferred.' ;;
esac
[[ $archive == *.sql.gz && $archive != -* ]] || fail 'Choose a file ending in .sql.gz.'

replace=false
defaults_file=''
while (( $# > 0 )); do
  case $1 in
    --replace)
      [[ $action == restore && $replace == false ]] || fail "$usage"
      replace=true
      shift
      ;;
    --defaults-file)
      [[ $# -ge 2 && -z $defaults_file && $2 == /* ]] || fail "$usage"
      defaults_file=$2
      shift 2
      ;;
    *) fail "$usage" ;;
  esac
done
require_root

for command in mysql mysqldump gzip mktemp ln; do
  command -v "$command" >/dev/null || fail "Required command not found: $command"
done

connection=(--no-defaults --protocol=socket --user=root)
if [[ -n $defaults_file ]]; then
  [[ -f $defaults_file && ! -L $defaults_file && -O $defaults_file ]] ||
    fail 'MySQL defaults file must be a regular, root-owned file, not a symlink.'
  permissions=$(stat -c '%a' -- "$defaults_file")
  (( (8#$permissions & 077) == 0 )) || fail 'MySQL defaults file must not be accessible to group/others (use chmod 600).'
  connection=("--defaults-file=$defaults_file")
fi

# Refuse invalid paths before starting any database operations.
if [[ $action == backup ]]; then
  [[ ! -e $archive && ! -L $archive ]] || fail 'Backup output already exists; choose another filename.'
  [[ -d $(dirname -- "$archive") ]] || fail 'Backup output directory does not exist.'
else
  [[ -f $archive && ! -L $archive ]] || fail 'Restore input must be a regular .sql.gz file, not a symlink.'
  [[ -t 0 ]] || fail 'Restore requires a terminal to confirm the destination database.'
fi

run_start mysql-backup "$database_name" "action=$action" "replace=$replace"
umask 077
pending_backup=''
restore_copy=''

run_cleanup() {
  [[ -z $pending_backup ]] || rm -f -- "$pending_backup"
  [[ -z $restore_copy ]] || rm -f -- "$restore_copy"
  return 0
}

query() {
  mysql "${connection[@]}" --batch --skip-column-names --execute "$1"
}

server_version=$(query 'SELECT VERSION();')
case $server_version in
  8.0.*|8.4.*) ;;
  *) fail "Unsupported server: $server_version. This script supports Oracle MySQL 8.0 and 8.4." ;;
esac
[[ $server_version != *MariaDB* && $server_version != *Percona* ]] || fail 'MySQL forks require a separate migration.'

database_exists=$(query "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$database_name';")
[[ $database_exists == 1 ]] || fail "Database $database_name does not exist. Create it and its application user first."

write_backup() {
  local output=$1 nontransactional

  nontransactional=$(query "SELECT COUNT(*) FROM information_schema.TABLES
    WHERE TABLE_SCHEMA='$database_name' AND TABLE_TYPE='BASE TABLE' AND ENGINE <> 'InnoDB';")
  [[ $nontransactional == 0 ]] || fail 'Backup requires InnoDB tables; other engines need a separate locking/backup procedure.'

  pending_backup=$(mktemp -- "$(dirname -- "$output")/.mysql-backup.XXXXXX")
  # pipefail prevents a truncated dump wrapped in a valid gzip file from being
  # published as a successful backup. The final hard link cannot overwrite.
  mysqldump "${connection[@]}" \
    --single-transaction --quick --skip-lock-tables \
    --skip-databases --skip-add-drop-database --skip-force \
    --routines --events --triggers --hex-blob \
    --set-gtid-purged=OFF --no-tablespaces \
    --default-character-set=utf8mb4 "$database_name" | gzip -c > "$pending_backup"

  gzip -t -- "$pending_backup"
  ln -- "$pending_backup" "$output"
  rm -f -- "$pending_backup"
  pending_backup=''
  printf 'Backup saved (mode 600): %s\n' "$output"
}

if [[ $action == backup ]]; then
  write_backup "$archive"

  # The shared run record also tracks restores, which must not reset backup age.
  marker=${run_directory%/runs}/mysql-backup-$database_name.last
  pending_backup=$(mktemp "$marker.XXXXXX")
  date -u +%Y-%m-%dT%H:%M:%SZ > "$pending_backup"
  mv -fT -- "$pending_backup" "$marker"
  pending_backup=''
  exit 0
fi

# Validate the exact bytes we will import, even if the transfer file is in a
# directory writable by the administrator. Nothing destructive precedes this.
restore_copy=$(mktemp "$run_directory/.mysql-restore.XXXXXX")
cp -- "$archive" "$restore_copy"
gzip -t -- "$restore_copy"
sql_bytes=$(gzip -cd -- "$restore_copy" | wc -c)
(( sql_bytes > 0 )) || fail 'The backup contains no SQL.'

object_count=$(query "SELECT
  (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$database_name') +
  (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$database_name') +
  (SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA='$database_name');")
[[ $object_count =~ ^[0-9]+$ ]] || fail 'Could not count destination database objects.'
if (( object_count > 0 )) && [[ $replace != true ]]; then
  fail 'Destination is not empty. Use --replace to confirm replacement with an automatic safety backup.'
fi

server_hostname=$(query 'SELECT @@hostname;')
printf '\nDestination MySQL server: %s (%s)\nDatabase: %s\n' \
  "$server_hostname" "$server_version" "$database_name"
printf 'Existing objects: %s\nInput: %s\n' "$object_count" "$archive"
if [[ $replace == true ]]; then
  echo 'Replacement will save a safety backup, then DROP and recreate this database.'
fi
read -r -p "Stop application/worker writes first. Type $database_name to restore: " confirmation ||
  fail 'Input closed; restore cancelled.'
[[ $confirmation == "$database_name" ]] || fail 'Confirmation did not match; restore cancelled.'

if [[ $replace == true ]]; then
  # Preserve the destination's schema defaults and existing database-level
  # grants. The dump supplies table-level character sets/collations itself.
  schema_defaults=$(query "SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME
    FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$database_name';")
  read -r charset collation <<< "$schema_defaults"
  [[ $charset =~ ^[A-Za-z0-9_]+$ && $collation =~ ^[A-Za-z0-9_]+$ ]] ||
    fail 'Could not determine destination character set/collation.'

  safety_directory=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/backups
  [[ ! -L $safety_directory ]] || fail 'Refusing symlinked safety backup directory.'
  mkdir -p -- "$safety_directory"
  [[ -d $safety_directory && -O $safety_directory ]] || fail 'Safety backup directory must be root-owned.'
  chmod 700 "$safety_directory"
  safety_backup=$safety_directory/mysql-$database_name-before-restore-$(date -u +%Y%m%dT%H%M%SZ)-$$.sql.gz
  write_backup "$safety_backup"

  mysql "${connection[@]}" <<SQL
DROP DATABASE \`$database_name\`;
CREATE DATABASE \`$database_name\` CHARACTER SET $charset COLLATE $collation;
SQL
fi

if ! gzip -cd -- "$restore_copy" | mysql "${connection[@]}" \
  --binary-mode --skip-force --skip-reconnect \
  --default-character-set=utf8mb4 --database="$database_name"; then
  fail 'Import failed; the destination may contain partial data. Keep the app offline and inspect before retrying.'
fi

printf '\nRestored database: %s\n' "$database_name"
echo 'Destination MySQL users/passwords were not changed.'
echo 'Configure the app with its destination credentials; verify it before resuming traffic/workers.'

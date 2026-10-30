#!/usr/bin/env bash
#
# Create a MySQL database and two local login accounts with saved credentials.
#
# Usage:
#   sudo ./database.sh NAME
#   Example: sudo ./database.sh app
#
# Requirements and input:
#   Bash, adjacent common.sh, root, mysql client, openssl, and a running MySQL
#   server. The mysql client's default connection must authenticate with enough
#   privileges to inspect mysql.user, create databases/users, and grant access.
#   Client option files can affect that connection; no host or login is forced.
#   NAME must start with a lowercase letter and contain only lowercase letters,
#   digits and underscores, with at most 27 characters so NAME_user fits MySQL
#   usernames (32 characters). No password argument exists.
#
# Actions, in order:
#   1. Query for an existing database named NAME or any MySQL account named NAME_user
#      (at any host). Refuse if either exists, or /root/database-NAME.txt exists.
#   2. Set umask 077 and generate a password from 24 random bytes, encoded as
#      48 hexadecimal characters. Write /root/database-NAME.txt with connection
#      keys: DB_CONNECTION=mysql, DB_HOST=127.0.0.1, DB_PORT=3306,
#      DB_DATABASE=NAME, DB_USERNAME=NAME_user, and DB_PASSWORD. A new file is mode 600.
#   3. Create database NAME with utf8mb4, then NAME_user@localhost and
#      NAME_user@127.0.0.1 using that password. Grant access to NAME.* only.
#   4. Print the credential file path, without printing the password.
#
# Credentials go to mysql through stdin rather than command arguments. This
# script does not edit application environment files, migrate schemas, create
# remote accounts, drop existing data, or rotate an existing user's password.
#
# Reruns and failures:
#   This is creation-only; rerunning after success is refused. SQL statements
#   are not wrapped in a transaction and may leave partial objects on failure.
#   The credential file is written before SQL and retained if SQL fails. Inspect
#   both the file and database objects before retrying; nothing is rolled back.
#   Same-target runs are locked; run different administrative commands sequentially.

source "$(dirname "$0")/common.sh"

[[ $# == 1 ]] || fail 'Usage: database.sh NAME'

database_name=$1
validate_name "$database_name"

database_user=${database_name}_user
[[ ${#database_user} -le 32 ]] ||
  fail 'Database names must be at most 27 characters so the _user username fits MySQL limits.'

require_root

run_start database "$database_name"

# Refuse existing objects: reruns must never rotate credentials unexpectedly.
existing_objects=$(mysql --batch --skip-column-names <<SQL
SELECT
    (SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$database_name')
    + (SELECT COUNT(*) FROM mysql.user WHERE User='$database_user');
SQL
)
[[ $existing_objects == 0 ]] || fail 'Database or user already exists.'

# Database-level grants treat underscores as wildcards unless partial revokes
# are enabled. Keep grants restricted to this exact database in either mode.
grant_database=$database_name
if [[ $database_name == *_* ]]; then
  partial_revokes=$(mysql --batch --skip-column-names -e 'SELECT @@global.partial_revokes;')
  case $partial_revokes in
    0) grant_database=${database_name//_/\\_} ;;
    1) ;;
    *) fail 'Could not determine MySQL database grant wildcard behavior.' ;;
  esac
fi

credential_file=/root/database-$database_name.txt
[[ ! -e $credential_file ]] || fail 'Credential file already exists.'

umask 077
password=$(openssl rand -hex 24)

printf 'DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=%s\nDB_USERNAME=%s\nDB_PASSWORD=%s\n' \
  "$database_name" "$database_user" "$password" > "$credential_file"

# Keep credentials off the process argument list and out of terminal output.
mysql <<SQL
CREATE DATABASE \`$database_name\` CHARACTER SET utf8mb4;
CREATE USER '$database_user'@'localhost' IDENTIFIED BY '$password';
CREATE USER '$database_user'@'127.0.0.1' IDENTIFIED BY '$password';
GRANT ALL PRIVILEGES ON \`$grant_database\`.* TO '$database_user'@'localhost';
GRANT ALL PRIVILEGES ON \`$grant_database\`.* TO '$database_user'@'127.0.0.1';
SQL

echo "Created database and user. Credentials: $credential_file (root-only)."

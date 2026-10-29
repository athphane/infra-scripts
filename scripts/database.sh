#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
[[ $# == 1 ]] || fail 'Usage: database.sh NAME'
name "$1"
[[ $1 =~ ^[a-z][a-z0-9]*$ ]] || fail 'Database names must contain only lowercase letters and digits.'
root
# Refuse existing objects: reruns must never rotate credentials unexpectedly.
exists=$(mysql --batch --skip-column-names -e "SELECT (SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$1') + (SELECT COUNT(*) FROM mysql.user WHERE User='$1');")
[[ $exists == 0 ]] || fail 'Database or user already exists.'
credential=/root/database-$1.txt
[[ ! -e $credential ]] || fail 'Credential file already exists.'
umask 077
password=$(openssl rand -hex 24)
printf 'DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=%s\nDB_USERNAME=%s\nDB_PASSWORD=%s\n' "$1" "$1" "$password" > "$credential"
# Keep credentials off the process argument list and out of terminal output.
mysql <<SQL
CREATE DATABASE \`$1\` CHARACTER SET utf8mb4;
CREATE USER '$1'@'localhost' IDENTIFIED BY '$password';
CREATE USER '$1'@'127.0.0.1' IDENTIFIED BY '$password';
GRANT ALL PRIVILEGES ON \`$1\`.* TO '$1'@'localhost';
GRANT ALL PRIVILEGES ON \`$1\`.* TO '$1'@'127.0.0.1';
SQL
echo "Created database and user. Credentials: $credential (root-only)."

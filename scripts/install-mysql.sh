#!/usr/bin/env bash
# Install Oracle MySQL 8.4 LTS on Ubuntu 22.04/24.04 amd64.
# Usage: sudo ./install-mysql.sh
# Requires root, systemd, APT/network access, common.sh and lib/.
# Adds a fingerprint-verified, scoped HTTPS repository and an 8.4 version pin.
# Existing MySQL must run with root socket authentication, version 8.0.35+ or 8.4.
# Refuses legacy password accounts; migrate them before upgrading to 8.4.
# Backs up configuration/repository files and dumps existing databases (including
# users) under /root/mysql-backup.* before package installation. The dump locks
# tables: stop application writes/DDL and schedule downtime before running.
# Intended for fresh/simple servers, not replicated or clustered installations.
# Review Oracle's upgrade prerequisites for existing application databases.
# Package scripts perform an in-place upgrade and may restart the service.
# Validates configuration and verifies the running server version and loopback
# bindings. No accounts/passwords are changed and no data is deleted.
# Failures retain completed changes and backups; no automatic rollback. A major
# upgrade cannot be undone by reinstalling 8.0 over the upgraded data directory.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"
source "$(dirname "$0")/lib/mysql.sh"

[[ $# == 0 ]] || fail 'Usage: install-mysql.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

source /etc/os-release
case ${VERSION_CODENAME:-} in
  jammy|noble) ;;
  *) fail 'This MySQL installer supports Ubuntu 22.04 (jammy) and 24.04 (noble).' ;;
esac
[[ $(dpkg --print-architecture) == amd64 ]] ||
  fail 'This MySQL installer requires Oracle Ubuntu amd64 packages.'

run_start install-mysql server

config=/etc/mysql/mysql.conf.d/90-infra-local.cnf
repository=/etc/apt/sources.list.d/infra-mysql.list
preferences=/etc/apt/preferences.d/99infra-mysql
keyring=/usr/share/keyrings/infra-mysql.gpg
for file in /etc/mysql /etc/mysql/mysql.conf.d "$config" "$repository" "$preferences" "$keyring"; do
  [[ ! -L $file ]] || fail "Refusing symlinked MySQL configuration/repository path: $file"
done

backup_dir=$(mktemp -d /root/mysql-backup.XXXXXX)
echo "Database, configuration and repository backup: $backup_dir"
for file in /etc/mysql "$repository" "$preferences" "$keyring"; do
  if [[ -e $file ]]; then
    cp -a --parents "$file" "$backup_dir/"
  fi
done

mysql_socket=(--no-defaults --protocol=socket --user=root --batch --skip-column-names)
if [[ -x /usr/sbin/mysqld ]]; then
  version=$(mysql "${mysql_socket[@]}" -e 'SELECT VERSION();')
  mysql_check_version "$version"

  legacy_accounts=$(mysql "${mysql_socket[@]}" \
    -e "SELECT COUNT(*) FROM mysql.user WHERE plugin='mysql_native_password';")
  [[ $legacy_accounts == 0 ]] ||
    fail 'Migrate mysql_native_password accounts to caching_sha2_password before upgrading; passwords are not changed automatically.'

  /usr/sbin/mysqld --validate-config
  # A global read lock also covers nontransactional tables. Do not use this
  # system-schema dump as a direct import into a different major release.
  (umask 077
    mysqldump --no-defaults --protocol=socket --user=root \
      --all-databases --routines --events --triggers --hex-blob \
      --lock-all-tables --set-gtid-purged=OFF > "$backup_dir/all-databases.sql.partial")
  mv "$backup_dir/all-databases.sql.partial" "$backup_dir/all-databases.sql"
  echo "MySQL $version backed up; package installation will restart the server."
elif [[ -d /var/lib/mysql/mysql ]]; then
  fail 'Existing MySQL data without a server binary; recover/review it before installing.'
fi

refresh_packages
install_packages curl gnupg ca-certificates

key_dir=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$key_dir"
}
mkdir -m 700 "$key_dir/gnupg"
export GNUPGHOME=$key_dir/gnupg
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --retry 3 --connect-timeout 15 --max-time 120 \
  https://repo.mysql.com/RPM-GPG-KEY-mysql-2025 -o "$key_dir/mysql.key"
mysql_verify_key "$key_dir/mysql.key"
gpg --batch --dearmor --output "$key_dir/mysql.gpg" "$key_dir/mysql.key"

install -m 644 "$key_dir/mysql.gpg" "$keyring"
printf 'deb [signed-by=%s] https://repo.mysql.com/apt/ubuntu/ %s mysql-8.4-lts\n' \
  "$keyring" "$VERSION_CODENAME" > "$repository"
cat > "$preferences" <<'CONF'
Package: mysql-* libmysqlclient*
Pin: version 8.4.*
Pin-Priority: 990

Package: mysql-* libmysqlclient*
Pin: version *
Pin-Priority: -1
CONF
chmod 644 "$repository" "$preferences"

refresh_packages
mysql_verify_candidates
install_packages mysql-server mysql-client

install -d -m 755 /etc/mysql/mysql.conf.d
cat > "$config" <<'CONF'
[mysqld]
bind-address = 127.0.0.1
mysqlx-bind-address = 127.0.0.1
CONF

/usr/sbin/mysqld --validate-config

systemctl enable mysql
systemctl restart mysql

version=$(mysql "${mysql_socket[@]}" -e 'SELECT VERSION();')
[[ $version == 8.4.* ]] || fail "Expected a running MySQL 8.4 server, got $version."

bindings=$(mysql "${mysql_socket[@]}" \
  -e 'SELECT @@global.bind_address, @@global.mysqlx_bind_address;')
[[ $bindings == $'127.0.0.1\t127.0.0.1' ]] ||
  fail 'MySQL effective bindings are not loopback; inspect conflicting configuration.'

mysql --version
echo "MySQL $version is ready on loopback. Use database.sh NAME to create an application database/user."

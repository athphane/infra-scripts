#!/usr/bin/env bash
# Install repository-packaged MySQL on Ubuntu. Usage: sudo ./install-mysql.sh
# Requires root, Ubuntu/systemd, APT access, common.sh and lib/packages.sh.
# Installs mysql-server/client, backs up an existing managed override, writes
# /etc/mysql/mysql.conf.d/90-infra-local.cnf to bind SQL and X Protocol to
# 127.0.0.1, validates configuration, enables/restarts mysql, and verifies SQL.
# Requires local root socket authentication; no password is supplied or changed.
# Reruns may upgrade packages and restart the service, interrupting connections.
# No database/user creation, data removal, firewall changes, or major migration.
# Failures leave completed changes and print the backup directory for recovery.
# Package scripts may start services before our override is applied; intended
# for a fresh server. Existing remote clients lose access after the restart.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-mysql.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-mysql server

refresh_packages
install_packages mysql-server mysql-client

config=/etc/mysql/mysql.conf.d/90-infra-local.cnf
[[ ! -L $config ]] || fail 'Refusing symlinked MySQL override.'

backup_dir=$(mktemp -d /root/mysql-config.XXXXXX)
[[ ! -e $config ]] || cp -a "$config" "$backup_dir/"
echo "Configuration backup: $backup_dir"

cat > "$config" <<'CONF'
[mysqld]
bind-address = 127.0.0.1
mysqlx-bind-address = 127.0.0.1
CONF

/usr/sbin/mysqld --validate-config

systemctl enable mysql
systemctl restart mysql

bind_address=$(mysql \
  --no-defaults --protocol=socket --user=root --batch --skip-column-names \
  -e 'SELECT @@global.bind_address;')
[[ $bind_address == 127.0.0.1 ]] ||
  fail 'MySQL effective bind address is not loopback; inspect conflicting configuration.'

echo 'MySQL is ready on loopback. Use database.sh NAME to create an application database/user.'

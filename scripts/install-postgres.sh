#!/usr/bin/env bash
# Install repository-default PostgreSQL on Ubuntu.
# Usage: sudo ./install-postgres.sh
# Requires root, Ubuntu/systemd, APT access, common.sh and lib/packages.sh.
# Installs postgresql/client/contrib using repository defaults. Requires exactly
# one cluster named main; refuses ambiguous multi-cluster configurations without
# changing their settings. Does not automatically migrate an existing major.
# Backs up postgresql.conf, uses pg_conftool to bind to 127.0.0.1, enables the
# cluster's systemd unit, restarts it, and checks effective settings/readiness.
# Uses postgres OS-user peer authentication over the local socket. Preserves
# pg_hba.conf, passwords, roles, databases, ports, and other settings. Authentication
# customizations can make verification fail and need administrator review.
# Reruns may upgrade packages and restart the cluster. Failed checks leave prior
# completed changes; restore the printed backup if needed. No data is deleted.
# No firewall changes or application database/user creation. Package scripts may
# start the initial cluster before this override is applied. Fresh servers only.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-postgres.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-postgres server

refresh_packages
install_packages postgresql postgresql-client postgresql-contrib

mapfile -t clusters < <(pg_lsclusters --no-header)
[[ ${#clusters[@]} == 1 ]] ||
  fail 'Expected exactly one PostgreSQL cluster; select/configure existing clusters manually.'
read -r version cluster port _ <<< "${clusters[0]}"
[[ $version =~ ^[0-9]+$ && $cluster == main && $port =~ ^[0-9]+$ ]] ||
  fail 'Expected a standard main cluster.'
config=/etc/postgresql/$version/$cluster/postgresql.conf
[[ ! -L $config ]] || fail 'Refusing symlinked PostgreSQL configuration.'

backup_dir=$(mktemp -d /root/postgres-config.XXXXXX)
cp -a "$config" "$backup_dir/"
echo "Configuration backup: $backup_dir"

pg_conftool "$version" "$cluster" set listen_addresses '127.0.0.1'

systemctl enable "postgresql@$version-$cluster.service"
pg_ctlcluster "$version" "$cluster" restart

listen_addresses=$(runuser -u postgres -- psql \
  -X -h /var/run/postgresql -p "$port" -d postgres \
  -Atc 'SHOW listen_addresses;')
[[ $listen_addresses == 127.0.0.1 ]] ||
  fail 'PostgreSQL binding is overridden; inspect postgresql.auto.conf and includes.'
pg_isready -h 127.0.0.1 -p "$port"

echo "PostgreSQL $version/$cluster ready on 127.0.0.1:$port. Create application roles/databases separately."

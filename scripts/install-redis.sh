#!/usr/bin/env bash
# Install repository-packaged Redis on Ubuntu. Usage: sudo ./install-redis.sh
# Requires root, Ubuntu/systemd, APT access, common.sh and lib/packages.sh.
# Installs redis-server/tools. Backs up redis.conf and an existing managed file,
# then places a final include of /etc/redis/infra-local.conf in redis.conf.
# The override sets bind 127.0.0.1 and protected-mode yes. Enables/restarts the
# service and checks PING and effective settings on the default TCP port 6379.
# Existing ACL/password/custom-port configurations are preserved and can make
# unauthenticated verification fail; do not pass secrets as command arguments.
# No application ACLs, password generation, persistence tuning, eviction policy,
# firewall changes, or data deletion. Local users can access a fresh default
# Redis instance; configure application ACLs separately if users are untrusted.
# Reruns may upgrade packages/restart Redis. Failures retain completed changes
# and a printed root-only config backup. Package scripts may initially start
# Redis before this override is applied. Intended for fresh servers.
# Refuses an installed/running Valkey server to prevent port conflicts.
# No automatic migration, removal, or compatibility-binary replacement occurs.
# Packages must be available in configured APT repositories; none are added.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-redis.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-redis server

# These alternatives share port 6379; replacing a server is a separate migration.
if [[ $(dpkg-query -W -f='${Status}' valkey-server 2>/dev/null || true) == 'install ok installed' ]] ||
   systemctl is-active --quiet valkey-server; then
  fail 'Valkey is already installed/running. Migrate it explicitly before installing this alternative.'
fi

refresh_packages
install_packages redis-server redis-tools

config=/etc/redis/redis.conf
override=/etc/redis/infra-local.conf
[[ ! -L $config && ! -L $override ]] || fail 'Refusing symlinked Redis configuration.'

backup_dir=$(mktemp -d /root/redis-config.XXXXXX)
cp -a "$config" "$backup_dir/"
[[ ! -e $override ]] || cp -a "$override" "$backup_dir/"
echo "Configuration backup: $backup_dir"

cat > "$override" <<'CONF'
bind 127.0.0.1
protected-mode yes
CONF

chown root:redis "$override"
chmod 640 "$override"

# Move our include to the end so later local settings cannot override it.
sed -i '\|^include /etc/redis/infra-local.conf$|d' "$config"
printf '\ninclude %s\n' "$override" >> "$config"

systemctl enable redis-server
systemctl restart redis-server

[[ $(redis-cli -h 127.0.0.1 --raw PING) == PONG ]] ||
  fail 'Redis PING failed; inspect service/authentication settings.'
[[ $(redis-cli -h 127.0.0.1 --raw CONFIG GET bind | tail -n 1) == 127.0.0.1 ]] ||
  fail 'Redis is not bound exclusively to loopback.'
[[ $(redis-cli -h 127.0.0.1 --raw CONFIG GET protected-mode | tail -n 1) == yes ]] ||
  fail 'Redis protected mode is not enabled.'

echo 'Redis ready on 127.0.0.1:6379 with protected mode enabled.'

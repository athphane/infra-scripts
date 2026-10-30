#!/usr/bin/env bash
# Install repository-packaged Valkey on Ubuntu. Usage: sudo ./install-valkey.sh
# Requires root, Ubuntu/systemd, APT access, common.sh and lib/packages.sh.
# Installs valkey-server/tools. Backs up valkey.conf and an existing managed file,
# then places a final include of /etc/valkey/infra-local.conf in valkey.conf.
# The override sets bind 127.0.0.1 and protected-mode yes. Enables/restarts the
# service and checks PING and effective settings on the default TCP port 6379.
# Existing ACL/password/custom-port configurations are preserved and can make
# unauthenticated verification fail; do not pass secrets as command arguments.
# No application ACLs, password generation, persistence tuning, eviction policy,
# firewall changes, or data deletion. Local users can access a fresh default
# Valkey instance; configure application ACLs separately if users are untrusted.
# Reruns may upgrade packages/restart Valkey. Failures retain completed changes
# and a printed root-only config backup. Package scripts may initially start
# Valkey before this override is applied. Intended for fresh servers.
# Refuses an installed/running Redis server to prevent port conflicts.
# No automatic migration, removal, or compatibility-binary replacement occurs.
# Packages must be available in configured APT repositories; none are added.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-valkey.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-valkey server

# These alternatives share port 6379; replacing a server is a separate migration.
if [[ $(dpkg-query -W -f='${Status}' redis-server 2>/dev/null || true) == 'install ok installed' ]] ||
   systemctl is-active --quiet redis-server; then
  fail 'Redis is already installed/running. Migrate it explicitly before installing this alternative.'
fi

refresh_packages
install_packages valkey-server valkey-tools

config=/etc/valkey/valkey.conf
override=/etc/valkey/infra-local.conf
[[ ! -L $config && ! -L $override ]] || fail 'Refusing symlinked Valkey configuration.'

backup_dir=$(mktemp -d /root/valkey-config.XXXXXX)
cp -a "$config" "$backup_dir/"
[[ ! -e $override ]] || cp -a "$override" "$backup_dir/"
echo "Configuration backup: $backup_dir"

cat > "$override" <<'CONF'
bind 127.0.0.1
protected-mode yes
CONF

chown root:valkey "$override"
chmod 640 "$override"

# Move our include to the end so later local settings cannot override it.
sed -i '\|^include /etc/valkey/infra-local.conf$|d' "$config"
printf '\ninclude %s\n' "$override" >> "$config"

systemctl enable valkey-server
systemctl restart valkey-server

[[ $(valkey-cli -h 127.0.0.1 --raw PING) == PONG ]] ||
  fail 'Valkey PING failed; inspect service/authentication settings.'
[[ $(valkey-cli -h 127.0.0.1 --raw CONFIG GET bind | tail -n 1) == 127.0.0.1 ]] ||
  fail 'Valkey is not bound exclusively to loopback.'
[[ $(valkey-cli -h 127.0.0.1 --raw CONFIG GET protected-mode | tail -n 1) == yes ]] ||
  fail 'Valkey protected mode is not enabled.'

echo 'Valkey ready on 127.0.0.1:6379 with protected mode enabled.'

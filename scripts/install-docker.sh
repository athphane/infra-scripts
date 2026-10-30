#!/usr/bin/env bash
# Install official Docker Engine in rootless mode for an existing local user.
#
# Usage: sudo ./install-docker.sh USER
# Requires root, Ubuntu/systemd, active UFW with IPv6 enabled, APT/network access,
# common.sh and lib/packages.sh. USER must be a normal local account with a home
# directory and at least one 65536-entry range in both /etc/subuid and /etc/subgid.
# provision.sh-created users normally receive these ranges from useradd. Missing
# ranges require an administrator to allocate non-overlapping IDs before retrying.
#
# Refuses installed conflicting distro Docker/containerd/runc packages and an
# active system Docker service/socket. This is not a rootful-to-rootless migration.
# Refuses other Docker APT definitions, rather than producing duplicate sources.
# Adds Docker's official HTTPS APT repository and its dedicated Signed-By key;
# preserves an identical managed source on reruns, refuses differing content.
# Masks system docker.service/docker.socket BEFORE installing official packages
# so package scripts cannot start a rootful daemon. Masks remain on failure.
# Installs docker-ce, CLI, rootless extras, containerd.io, Compose/Buildx plugins,
# uidmap, dbus-user-session, slirp4netns, fuse-overlayfs, jq, and prerequisites.
# Does not add USER to the privileged docker group or relax AppArmor/sysctls.
#
# Enables lingering and starts USER's systemd manager. Runs Docker's packaged
# rootless setup tool as USER with the proper runtime directory/session bus.
# Merges ~/.config/docker/daemon.json, retaining other settings, and backs up an
# existing file with a unique suffix. Sets default bridge and newly created
# bridge-network port binding to 127.0.0.1. Existing networks and explicitly
# specified publish addresses are unaffected; e.g. -p 0.0.0.0:8080:80 exposes a
# host listener subject to host firewall policy. No UFW rules are added/removed.
# Rootless published ports use user-space forwarding, not rootful host Docker
# DNAT rules. Do not assume remote firewall reachability was tested by this script.
#
# Enables/restarts the user service, selects the rootless CLI context, and checks
# the daemon's rootless security option and Compose/Buildx. Data lives under
# ~/.local/share/docker; socket is /run/user/UID/docker.sock. Use docker as USER,
# without sudo. Other users have separate contexts/storage. No test image pulls.
# Ports below 1024 are not enabled: prefer host nginx -> 127.0.0.1:HIGH_PORT.
# Default forwarding may hide client IPs; cgroup limits require cgroup v2/systemd.
# NFS Docker data directories and workloads requiring host privileges are unsuitable.
#
# Reruns update packages and restart USER's daemon (interrupting its containers).
# Existing Docker data is retained. Failures leave completed package, source,
# mask, lingering, and user-config changes; no automatic rollback or rootful
# fallback. Review the printed daemon.json backup if configuration fails.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 1 ]] || fail 'Usage: install-docker.sh USER'

validate_name "$1"
docker_user=$1
[[ $docker_user != root ]] || fail 'Choose a non-root Docker user.'

require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-docker "$docker_user"

grep -q "^$docker_user:" /etc/passwd || fail 'Create the local login user first with provision.sh.'

docker_uid=$(id -u "$docker_user")
[[ $docker_uid -ge 1000 && $docker_uid -lt 65534 ]] || fail 'Use a normal non-system account.'

for mapping in /etc/subuid /etc/subgid; do
  awk -F: -v user="$docker_user" -v uid="$docker_uid" \
    '($1 == user || $1 == uid) && $3 >= 65536 {valid=1} END {exit !valid}' "$mapping" ||
    fail "Allocate a non-overlapping range of at least 65536 IDs for $docker_user in $mapping first."
done

command -v ufw >/dev/null || fail 'Configure UFW first with provision.sh.'
LC_ALL=C ufw status | grep -q '^Status: active$' || fail 'Enable and configure UFW before installing Docker.'
grep -Eq '^IPV6=yes$' /etc/default/ufw || fail 'Enable UFW IPv6 protection first.'

for package in \
  docker.io docker-compose docker-compose-v2 docker-doc \
  docker-buildx podman-docker containerd runc; do
  if [[ $(dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true) == 'install ok installed' ]]; then
    fail "Conflicting package $package is installed. Review existing workloads and remove it manually first."
  fi
done

for unit in docker.service docker.socket; do
  if systemctl is-active --quiet "$unit"; then
    fail "System $unit is active. Migrate existing rootful workloads before installing rootless Docker."
  fi
done
[[ ! -S /var/run/docker.sock ]] ||
  fail 'A system Docker socket exists; inspect the existing daemon first.'

exec 9>/run/infra-install-docker.lock
flock -n 9 || fail 'Another Docker installation is active.'

work_dir=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$work_dir"
}

source /etc/os-release
codename=${UBUNTU_CODENAME:-$VERSION_CODENAME}
architecture=$(dpkg --print-architecture)
source_file=/etc/apt/sources.list.d/infra-docker.sources
key_file=/etc/apt/keyrings/infra-docker.asc
[[ ! -L $source_file && ! -L $key_file ]] || fail 'Refusing symlinked Docker repository files.'

for existing_source in \
  /etc/apt/sources.list \
  /etc/apt/sources.list.d/*.list \
  /etc/apt/sources.list.d/*.sources; do
  [[ -f $existing_source && $existing_source != "$source_file" ]] || continue
  if grep -qE 'download\.docker\.com/linux/ubuntu' "$existing_source"; then
    fail "Existing Docker repository $existing_source needs reconciliation first."
  fi
done

cat > "$work_dir/docker.sources" <<CONF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $codename
Components: stable
Architectures: $architecture
Signed-By: $key_file
CONF

if [[ -e $source_file ]] && ! cmp -s "$source_file" "$work_dir/docker.sources"; then
  fail 'Managed Docker source differs; review it before changing release/architecture.'
fi

refresh_packages
install_packages \
  ca-certificates curl uidmap dbus-user-session \
  slirp4netns fuse-overlayfs jq

install -d -m 755 /etc/apt/keyrings
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --connect-timeout 15 --max-time 60 --retry 3 \
  https://download.docker.com/linux/ubuntu/gpg > "$work_dir/docker.asc"
[[ -s $work_dir/docker.asc ]] || fail 'Docker signing key download is empty.'
install -m 644 "$work_dir/docker.asc" "$key_file"
install -m 644 "$work_dir/docker.sources" "$source_file"
refresh_packages

systemctl mask docker.service docker.socket
install_packages \
  docker-ce docker-ce-cli containerd.io docker-ce-rootless-extras \
  docker-buildx-plugin docker-compose-plugin

loginctl enable-linger "$docker_user"
systemctl start "user@$docker_uid.service"

as_docker_user() {
  runuser -u "$docker_user" -- env \
    -u DOCKER_HOST -u DOCKER_CONTEXT -u DOCKER_CONFIG \
    -u XDG_CONFIG_HOME -u XDG_DATA_HOME \
    PATH=/usr/local/bin:/usr/bin:/bin \
    XDG_RUNTIME_DIR="/run/user/$docker_uid" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$docker_uid/bus" "$@"
}

# Write user-owned configuration as that user, never through root-owned redirects.
as_docker_user bash -s <<'USER_SCRIPT'
set -euo pipefail
umask 077

config_dir=~/.config/docker
mkdir -p "$config_dir"
config_file=$config_dir/daemon.json
pending=$(mktemp "$config_dir/.daemon.XXXXXX")
trap 'rm -f "$pending"' EXIT

if [[ -e $config_file ]]; then
  backup=$(mktemp "$config_dir/daemon.json.backup.XXXXXX")
  cp "$config_file" "$backup"
  echo "Docker configuration backup: $backup"
else
  printf '{}\n' > "$pending"
fi

input_file=$pending
[[ ! -e $config_file ]] || input_file=$config_file
updated=$(jq '
  if type != "object" then error("daemon.json must be an object") else . end
  | .ip = "127.0.0.1"
  | .["default-network-opts"].bridge["com.docker.network.bridge.host_binding_ipv4"] = "127.0.0.1"
' "$input_file")
printf '%s\n' "$updated" > "$pending"
dockerd --validate --config-file "$pending"
mv "$pending" "$config_file"
USER_SCRIPT

as_docker_user dockerd-rootless-setuptool.sh install
as_docker_user systemctl --user enable docker.service
as_docker_user systemctl --user restart docker.service
as_docker_user docker context use rootless

daemon_ready=false
for ((attempt = 1; attempt <= 20; attempt++)); do
  if security_options=$(as_docker_user docker --context rootless info \
    --format '{{json .SecurityOptions}}' 2> "$work_dir/docker-error"); then
    daemon_ready=true
    break
  fi
  sleep 1
done

if [[ $daemon_ready != true ]]; then
  cat "$work_dir/docker-error" >&2
  fail 'Rootless daemon did not become ready; inspect the user docker.service journal.'
fi

jq -e 'any(.[]; . == "name=rootless")' <<< "$security_options" >/dev/null ||
  fail 'Docker did not report rootless mode.'
as_docker_user docker --context rootless compose version
as_docker_user docker --context rootless buildx version
for unit in docker.service docker.socket; do
  [[ $(systemctl is-enabled "$unit" 2>/dev/null || true) == masked ]] ||
    fail "System $unit is not masked; inspect before running containers."
done

echo "Rootless Docker ready for $docker_user. Run docker without sudo as that user."
echo 'Publish app ports to loopback (127.0.0.1:3000:3000) and use host nginx for public HTTPS.'
echo 'Verify external UFW blocking from another machine before relying on it for public bindings.'

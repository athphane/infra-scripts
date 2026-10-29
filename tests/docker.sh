#!/usr/bin/env bash
# Exercise Docker's configuration merge in a temporary directory with a mocked
# daemon validator. No daemon, firewall, account, or repository changes occur.

set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

# Keep the variable literal so the extracted script resolves its test directory.
# shellcheck disable=SC2016
awk '
  /^as_docker_user bash -s/ {
    copying=1
    next
  }
  copying && /^USER_SCRIPT$/ {exit}
  copying {print}
' "$repo_dir/scripts/install-docker.sh" |
  sed 's|^config_dir=~/.config/docker$|config_dir=$TEST_DOCKER_CONFIG|' > "$work_dir/configure.sh"
export TEST_DOCKER_CONFIG=$work_dir/config
mkdir -p "$TEST_DOCKER_CONFIG" "$work_dir/bin"
cat > "$work_dir/bin/dockerd" <<'MOCK'
#!/usr/bin/env bash
[[ $1 == --validate && $2 == --config-file ]]
jq -e 'type == "object"' "$3" >/dev/null
MOCK
chmod +x "$work_dir/bin/dockerd"
export PATH="$work_dir/bin:$PATH"

bash "$work_dir/configure.sh"
jq -e '
  .ip == "127.0.0.1"
  and .["default-network-opts"].bridge["com.docker.network.bridge.host_binding_ipv4"] == "127.0.0.1"
' \
  "$TEST_DOCKER_CONFIG/daemon.json" >/dev/null

cat > "$TEST_DOCKER_CONFIG/daemon.json" <<'JSON'
{
  "log-driver": "local",
  "default-network-opts": {
    "bridge": {
      "com.docker.network.driver.mtu": "1400"
    }
  }
}
JSON
bash "$work_dir/configure.sh"
jq -e '.["log-driver"] == "local" and .["default-network-opts"].bridge["com.docker.network.driver.mtu"] == "1400"' \
  "$TEST_DOCKER_CONFIG/daemon.json" >/dev/null
compgen -G "$TEST_DOCKER_CONFIG/daemon.json.backup.*" >/dev/null

printf '[]\n' > "$TEST_DOCKER_CONFIG/daemon.json"
if bash "$work_dir/configure.sh" >/dev/null 2>&1; then
  echo 'Invalid daemon configuration was accepted.' >&2
  exit 1
fi
[[ $(cat "$TEST_DOCKER_CONFIG/daemon.json") == '[]' ]]

echo 'Docker configuration creation, preservation, backup, and rejection checks passed.'

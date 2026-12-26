#!/usr/bin/env bash
# Test argument rejection and package preflight using mocks; never install packages.

set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

for installer in "$repo_dir"/scripts/install-*.sh; do
  bash -n "$installer"
  if bash "$installer" unexpected --invalid > "$work_dir/output" 2>&1; then
    echo "Unexpected argument accepted: $installer" >&2
    exit 1
  fi
  grep -q 'Usage:' "$work_dir/output"
done

# shellcheck source=scripts/common.sh
source "$repo_dir/scripts/common.sh"
# shellcheck source=scripts/lib/packages.sh
source "$repo_dir/scripts/lib/packages.sh"

apt-cache() {
  if [[ $2 == unavailable ]]; then
    echo '  Candidate: (none)'
  else
    echo '  Candidate: 1.2.3'
  fi
}

apt-get() {
  printf '%s\n' "$@" > "$work_dir/apt-arguments"
  printf '%s\n' "${DEBIAN_FRONTEND:-}" > "$work_dir/frontend"
}

if (install_packages available unavailable) > "$work_dir/output" 2>&1; then
  echo 'Missing package candidate did not stop installation.' >&2
  exit 1
fi
[[ ! -e $work_dir/apt-arguments ]]
grep -q 'No APT candidate for unavailable' "$work_dir/output"

install_packages available
[[ $(cat "$work_dir/frontend") == noninteractive ]]
grep -qxF 'DPkg::Lock::Timeout=300' "$work_dir/apt-arguments"
grep -qxF 'available' "$work_dir/apt-arguments"

touch "$work_dir/local.deb"
install_packages "$work_dir/local.deb" available
grep -qxF "$work_dir/local.deb" "$work_dir/apt-arguments"

refresh_packages
grep -qxF 'APT::Update::Error-Mode=any' "$work_dir/apt-arguments"

echo 'Installer argument and package preflight checks passed.'

# Redirect the shortcut and state in a disposable checkout. No host APT calls.
fixture=$work_dir/scripts
cp -R "$repo_dir/scripts" "$fixture"
mkdir "$work_dir/tui"
cp "$repo_dir"/tui/*.{go,mod,sum,sh} "$work_dir/tui/"
cp -R "$repo_dir/tui/internal" "$work_dir/tui/"
sed -i "s|^shortcut=/usr/local/bin/infra$|shortcut=$work_dir/infra|; s|mkdir -p /usr/local/bin|:|" \
  "$fixture/install-infra.sh"
cat >> "$fixture/lib/packages.sh" <<'MOCK'

require_root() { :; }
require_ubuntu() { :; }
refresh_packages() { fail 'Unexpected package refresh.'; }
install_packages() { fail 'Unexpected package install.'; }

MOCK

export INFRA_STATE_DIR=$work_dir/state
for attempt in 1 2; do
  bash "$fixture/install-infra.sh" > "$work_dir/output"
  [[ -L $work_dir/infra && $work_dir/infra -ef $fixture/infra.sh ]]
done

rm "$work_dir/infra"
echo existing > "$work_dir/infra"
if bash "$fixture/install-infra.sh" > "$work_dir/output" 2>&1; then
  echo 'Installer accepted an unrelated command.' >&2
  exit 1
fi
grep -q 'Refusing to replace' "$work_dir/output"
grep -qx existing "$work_dir/infra"
echo 'Dashboard shortcut installation, rerun and conflict checks passed.'

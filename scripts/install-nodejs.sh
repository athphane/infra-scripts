#!/usr/bin/env bash
# Install the latest stable upstream Node.js release and bundled npm on Ubuntu.
#
# Usage: sudo ./install-nodejs.sh
# Requires root, Ubuntu, APT/network access, common.sh, and lib/packages.sh.
# Accepts no arguments and performs noninteractive package installation.
# Resolves the newest non-prerelease from nodejs.org on every run (minimum 24).
# Adds NodeSource's signed APT repository for that major and requires its exact
# upstream version; repository lag fails rather than installing an older Node.
# Supports amd64/arm64. Removes conflicting Ubuntu libnode-dev headers in the
# same transaction; APT replaces the separate npm package with bundled npm and
# may remove dependent distro development packages. No autoremove or purge.
# Other NodeSource source definitions must be reconciled before running.
# Does not install global npm tools, modify shell profiles, deploy applications,
# start services, run project installs, or replace user-managed Node versions.
# Other node binaries earlier on a user's PATH may still take precedence.
# Reruns follow newer releases, including majors. APT updates afterward stay on
# the configured major until this script runs again. Existing dpkg configuration
# is preserved. No nvm or version manager is installed.
# Failures return nonzero and leave completed package changes in place.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-nodejs.sh'
require_ubuntu

run_start install-nodejs server

architecture=$(dpkg --print-architecture)
[[ $architecture == amd64 || $architecture == arm64 ]] ||
  fail 'Latest NodeSource packages require amd64 or arm64.'

source_file=/etc/apt/sources.list.d/infra-nodejs.sources
key_file=/etc/apt/keyrings/infra-nodejs.gpg
preferences_file=/etc/apt/preferences.d/infra-nodejs
for file in "$source_file" "$key_file" "$preferences_file"; do
  [[ ! -L $file ]] || fail "Refusing symlinked Node.js repository file: $file"
done

for existing_source in \
  /etc/apt/sources.list \
  /etc/apt/sources.list.d/*.list \
  /etc/apt/sources.list.d/*.sources; do
  [[ -f $existing_source && $existing_source != "$source_file" ]] || continue
  if grep -qF 'deb.nodesource.com' "$existing_source"; then
    fail "Existing NodeSource repository $existing_source needs reconciliation first."
  fi
done

refresh_packages
install_packages ca-certificates curl gnupg jq

work_dir=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$work_dir"
}

curl_options=(
  --fail --silent --show-error --location
  --proto '=https' --proto-redir '=https'
  --connect-timeout 15 --max-time 120 --retry 3
)
curl "${curl_options[@]}" https://nodejs.org/dist/index.json -o "$work_dir/releases.json"
latest_version=$(jq -er '
  [.[] | select(.version | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))]
  | max_by(.version | ltrimstr("v") | split(".") | map(tonumber))
  | .version | ltrimstr("v")
' "$work_dir/releases.json")
[[ $latest_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Invalid upstream Node.js release.'
node_major=${latest_version%%.*}
(( node_major >= 24 )) || fail "Upstream returned an obsolete Node.js release: $latest_version"
repository_url=https://deb.nodesource.com/node_$node_major.x
echo "Installing latest stable Node.js $latest_version with bundled npm."

curl "${curl_options[@]}" https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
  -o "$work_dir/nodesource.asc"
gpg --batch --dearmor --output "$work_dir/nodesource.gpg" "$work_dir/nodesource.asc"

install -d -m 755 /etc/apt/keyrings
install -m 644 "$work_dir/nodesource.gpg" "$key_file"
cat > "$work_dir/nodejs.sources" <<CONF
Types: deb
URIs: $repository_url
Suites: nodistro
Components: main
Architectures: $architecture
Signed-By: $key_file
CONF
install -m 644 "$work_dir/nodejs.sources" "$source_file"
cat > "$work_dir/nodejs.preferences" <<'CONF'
Package: nodejs
Pin: origin deb.nodesource.com
Pin-Priority: 600
CONF
install -m 644 "$work_dir/nodejs.preferences" "$preferences_file"
refresh_packages

candidate=$(LC_ALL=C apt-cache policy nodejs | awk '/Candidate:/ {print $2}')
[[ $candidate == "$latest_version"-*nodesource* ]] ||
  fail "Latest Node.js $latest_version is unavailable from NodeSource (APT candidate: $candidate). Retry later."
LC_ALL=C apt-cache madison nodejs | awk -F '|' \
  -v candidate="$candidate" -v repository="$repository_url" '
    {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $3)
      split($3, source, /[[:space:]]+/)
      if ($2 == candidate && source[1] == repository && source[2] == "nodistro/main") found = 1
    }
    END {exit !found}
  ' || fail 'Node.js candidate is not from the expected NodeSource repository.'

# A single transaction replaces Ubuntu Node/npm and removes overlapping headers.
DEBIAN_FRONTEND=noninteractive apt-get \
  -o DPkg::Lock::Timeout=300 \
  -o Acquire::Retries=3 \
  -o Dpkg::Options::=--force-confdef \
  -o Dpkg::Options::=--force-confold \
  install -y "nodejs=$candidate" libnode-dev-

installed_version=$(/usr/bin/node --version)
[[ $installed_version == "v$latest_version" ]] ||
  fail "Expected Node.js v$latest_version, got $installed_version."
echo "$installed_version"
env PATH=/usr/bin:/bin /usr/bin/npm --version
echo 'Latest stable Node.js and bundled npm installed.'

#!/usr/bin/env bash
# Exercise source migration with fake APT commands and a temporary sources directory.
set -euo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
source "$repo_dir/scripts/common.sh"
source "$repo_dir/scripts/lib/php.sh"
source "$repo_dir/scripts/lib/php-repository.sh"

root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
directory=$root/sources.list.d
mkdir "$directory"
legacy_file=$directory/ondrej.list
new_file=$directory/php.sources
events=$root/events
legacy_entry='deb https://ppa.launchpadcontent.net/ondrej/php/ubuntu noble main'
sury_entry='deb https://packages.sury.org/php/ noble main'

apt-get() {
  echo "$*" >> "$events"
  if [[ $1 == indextargets ]]; then
    echo "https://packages.sury.org/php ${index_suite:-noble} Packages"
  fi
}

refresh_packages() {
  echo refresh >> "$events"
}

install_packages() {
  echo "install $*" >> "$events"
  [[ $* == debsuryorg-repository-php ]]
  printf 'Types: deb\nURIs: https://packages.sury.org/php/\nSuites: noble\nComponents: main\n' > "$new_file"
}

configure() {
  setup_php_repository "$root" "$root" noble
}

# Never accept metadata changes for other repositories or disable their files.
printf '%s\n%s\n' "$legacy_entry" 'deb https://example.com/ubuntu noble main' > "$legacy_file"
if (configure) 2>/dev/null; then
  echo 'Migrated a mixed source file.' >&2
  exit 1
fi
[[ -f $legacy_file && ! -e $events ]]

echo "$legacy_entry" > "$legacy_file"
configure
grep -F "Dir::Etc::sourcelist=$legacy_file" "$events" | grep -q -- '--allow-releaseinfo-change-label'
[[ $(grep -c -- '--allow-releaseinfo-change' "$events") == 1 ]]
grep -Fxq 'install debsuryorg-repository-php' "$events"
grep -Fxq "$legacy_entry" "$root"/php-ppa-backup.*/ondrej.list
[[ ! -e $legacy_file && $(php_source_files sury "$root") == "$new_file" ]]

# The next run reuses the repository. A missing replacement index keeps the PPA.
: > "$events"
configure
[[ $(head -1 "$events") == refresh ]]
if grep -q 'install ' "$events"; then
  exit 1
fi
echo "$legacy_entry" > "$legacy_file"
if (index_suite=jammy configure) 2>/dev/null; then
  echo 'Retired a PPA despite a mismatched replacement suite.' >&2
  exit 1
fi
[[ -f $legacy_file ]]
configure
[[ ! -e $legacy_file ]]

echo 'Enabled: no' >> "$new_file"
[[ -z $(php_source_files sury "$root") ]]
if (configure) 2>/dev/null; then
  echo 'Overwrote a disabled repository.' >&2
  exit 1
fi
rm "$new_file"
echo "$sury_entry" > "$directory/custom.list"
configure
[[ ! -e $new_file ]]

# Exercise the bootstrap path independently of keyrings installed on the host.
sed "s|/usr/share/keyrings/debsuryorg-archive-keyring.gpg|$root/keyring.gpg|" \
  "$repo_dir/scripts/lib/php-repository.sh" > "$root/bootstrap.sh"
source "$root/bootstrap.sh"
rm "$directory/custom.list"

install_packages() {
  echo "install $*" >> "$events"
}

curl() {
  printf 'unexpected package' > "${@: -1}"
}

if (configure) > "$root/output" 2>&1; then
  echo 'Accepted an invalid keyring package.' >&2
  exit 1
fi
grep -q 'Unexpected Sury keyring package' "$root/output"
[[ ! -e $new_file ]]

echo 'existing keyring' > "$root/keyring.gpg"
configure
grep -Fxq 'URIs: https://packages.sury.org/php/' "$new_file"
grep -Fxq 'Suites: noble' "$new_file"
grep -Fxq "Signed-By: $root/keyring.gpg" "$new_file"

echo 'PHP repository bootstrap, migration and rerun checks passed.'

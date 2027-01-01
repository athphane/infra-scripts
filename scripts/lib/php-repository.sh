#!/usr/bin/env bash
# Source after common.sh, packages.sh and php.sh. No side effects on source.

bootstrap_php_repository() (
  local destination=$1 suite=$2 temporary keyring checksum
  local key=/usr/share/keyrings/debsuryorg-archive-keyring.gpg

  refresh_packages
  install_packages ca-certificates curl

  temporary=$(mktemp -d)
  trap 'rm -rf -- "$temporary"' EXIT
  if [[ ! -s $key ]]; then
    keyring=$temporary/debsuryorg-archive-keyring.deb
    # Pin the upstream 2025.11.18 bootstrap package before running its maintainer scripts.
    checksum=7511384559c9ddf1d5ce5f60be429ae9d4e7d01d9480d6f1b7a30c0810cf8b60
    curl --fail --silent --show-error --location --proto '=https' --retry 3 \
      https://packages.sury.org/debsuryorg-archive-keyring.deb --output "$keyring"
    echo "$checksum  $keyring" | sha256sum --check ||
      fail 'Unexpected Sury keyring package. Review the upstream release before updating the checksum.'
    install_packages "$keyring"
  fi
  [[ -s $key ]] || fail 'Missing Sury archive keyring.'

  cat > "$temporary/php.sources" <<SOURCE
Types: deb
URIs: https://packages.sury.org/php/
Suites: $suite
Components: main
Signed-By: $key
SOURCE
  install -m 0644 "$temporary/php.sources" "$destination"
)

# Limit the one-time Label exception to a dedicated PHP PPA file.
refresh_php_source() {
  local file=$1
  shift
  apt-get -o "Dir::Etc::sourcelist=$file" -o Dir::Etc::sourceparts=- \
    -o APT::Get::List-Cleanup=0 -o APT::Update::Error-Mode=any \
    -o Acquire::Retries=3 update "$@"
}

verify_php_index() {
  local suite=$1
  apt-get indextargets --format '$(SITE) $(RELEASE) $(IDENTIFIER)' |
    awk -v suite="$suite" '
      $1 ~ /^https?:\/\/packages\.sury\.org\/php\/?$/ && $2 == suite && $3 == "Packages" {found=1}
      END {exit !found}
    ' || fail "No Sury PHP package index for Ubuntu $suite. Check the repository suite and architecture."
}

setup_php_repository() {
  local apt_directory=${1:-/etc/apt} backup_parent=${2:-/root}
  local destination=$apt_directory/sources.list.d/php.sources
  local suite legacy other sury file backup

  suite=${3:-$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")}
  [[ $suite =~ ^[a-z]+$ ]] || fail 'Missing Ubuntu release codename.'

  legacy=$(php_source_files legacy "$apt_directory")
  sury=$(php_source_files sury "$apt_directory")
  if [[ -n $legacy ]]; then
    other=$(php_source_files other "$apt_directory")
    while IFS= read -r file; do
      if [[ -L $file || $file == "$apt_directory/sources.list" ]] || grep -Fxq "$file" <<< "$other"; then
        fail "Separate the PHP PPA into a dedicated file under sources.list.d before migrating: $file"
      fi
    done <<< "$legacy"
  fi

  if [[ -z $sury ]]; then
    [[ ! -e $destination && ! -L $destination ]] ||
      fail "Review existing $destination before enabling the Sury repository."
    if [[ -n $legacy ]]; then
      while IFS= read -r file; do
        refresh_php_source "$file" --allow-releaseinfo-change-label
      done <<< "$legacy"
      install_packages debsuryorg-repository-php
    else
      bootstrap_php_repository "$destination" "$suite"
    fi
    sury=$(php_source_files sury "$apt_directory")
    [[ -n $sury ]] || fail 'No enabled Sury PHP repository found after setup.'
  fi

  if [[ -n $legacy ]]; then
    # Prove APT can fetch the replacement before retiring any legacy source.
    while IFS= read -r file; do
      refresh_php_source "$file"
    done <<< "$sury"
    verify_php_index "$suite"

    backup=$(mktemp -d "$backup_parent/php-ppa-backup.XXXXXXXX")
    echo "Moving obsolete PHP PPA files to $backup"
    while IFS= read -r file; do
      mv -- "$file" "$backup/"
    done <<< "$legacy"
  fi

  refresh_packages
  verify_php_index "$suite"
}

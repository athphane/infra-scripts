#!/usr/bin/env bash
# Usage: sudo ./scripts/install-infra.sh
# Install Gum and link the dashboard to this trusted Ubuntu checkout.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-infra.sh'
require_ubuntu
run_start install-infra server

directory=$(cd -- "$(dirname "$0")" && pwd -P)
dashboard=$directory/infra.sh
shortcut=/usr/local/bin/infra

[[ -x $dashboard && -f $directory/lib/infra.py ]] || fail 'Use a complete, executable scripts checkout.'
if [[ -e $shortcut || -L $shortcut ]]; then
  [[ -L $shortcut && $shortcut -ef $dashboard ]] ||
    fail "Refusing to replace $shortcut. Inspect the existing command first."
fi

if ! command -v gum >/dev/null; then
  key=/etc/apt/keyrings/charm.gpg
  source_file=/etc/apt/sources.list.d/charm.list
  repository="deb [signed-by=$key] https://repo.charm.sh/apt/ * *"

  # Reuse a matching manual installation without replacing administrator files.
  if [[ -e $source_file || -L $source_file ]]; then
    [[ -f $source_file && ! -L $source_file && $(cat "$source_file") == "$repository" ]] ||
      fail "Unexpected source configuration in $source_file."
  fi

  if [[ -L $key || ( -e $key && ! -f $key ) ]]; then
    fail "Expected a regular signing key at $key."
  fi

  if [[ ! -f $key || ! -f $source_file ]]; then
    # A source left without its key would prevent APT from refreshing.
    if [[ ! -f $source_file ]]; then
      refresh_packages
      install_packages ca-certificates curl gpg
    fi

    temporary=$(mktemp -d)
    run_cleanup() {
      rm -rf -- "$temporary"
    }

    curl --fail --silent --show-error --location --proto '=https' \
      --connect-timeout 15 --max-time 120 --retry 3 \
      https://repo.charm.sh/apt/gpg.key -o "$temporary/charm.asc"
    gpg --batch --dearmor -o "$temporary/charm.gpg" "$temporary/charm.asc"
    fingerprint=$(
      gpg --homedir "$temporary" --batch --show-keys --with-colons "$temporary/charm.gpg" |
        awk -F: '$1 == "pub" { primary = 1 } primary && $1 == "fpr" { print $10; primary = 0 }'
    )
    [[ $fingerprint == ED927B38BE981E53CA09153D03BBF595D4DFD35C ]] ||
      fail 'Unexpected Charm signing key. Review upstream key changes before continuing.'

    if [[ -e $key || -L $key ]]; then
      cmp -s "$key" "$temporary/charm.gpg" ||
        fail "Refusing to replace $key."
    else
      mkdir -p /etc/apt/keyrings
      install -m 644 "$temporary/charm.gpg" "$key"
    fi

    if [[ ! -f $source_file ]]; then
      printf '%s\n' "$repository" > "$temporary/charm.list"
      install -m 644 "$temporary/charm.list" "$source_file"
    fi
  fi

  refresh_packages
  install_packages gum python3
elif [[ ! -x /usr/bin/python3 ]]; then
  refresh_packages
  install_packages python3
fi

gum --version
"$dashboard" --help >/dev/null

if [[ ! -L $shortcut ]]; then
  mkdir -p /usr/local/bin
  ln -sT -- "$dashboard" "$shortcut"
fi

echo "Dashboard ready at $shortcut. Run sudo infra to open it."

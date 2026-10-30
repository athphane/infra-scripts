#!/usr/bin/env bash
# Install upstream Composer, independent of Ubuntu's older shared PHP libraries.
# Source after common.sh. Requires curl, CA certificates, and the selected PHP CLI.
# Each call refreshes to the stable release compatible with that PHP runtime.
# A subshell keeps temporary-file cleanup separate from entry-point run history.
install_composer() (
  local php_binary=$1
  local destination=${2:-/usr/local/bin/composer}
  local temporary_directory expected_checksum actual_checksum

  temporary_directory=$(mktemp -d) || return 1
  trap 'rm -rf -- "$temporary_directory"' EXIT

  expected_checksum=$(curl --fail --silent --show-error --location \
    https://composer.github.io/installer.sig) || return 1
  curl --fail --silent --show-error --location \
    https://getcomposer.org/installer \
    --output "$temporary_directory/installer.php" || return 1

  actual_checksum=$("$php_binary" -r 'echo hash_file("sha384", $argv[1]);' \
    "$temporary_directory/installer.php") || return 1
  if [[ ! $expected_checksum =~ ^[[:xdigit:]]{96}$ ||
        $actual_checksum != "$expected_checksum" ]]; then
    echo 'Error: Composer installer checksum verification failed.' >&2
    return 1
  fi

  "$php_binary" "$temporary_directory/installer.php" \
    --install-dir="$temporary_directory" --filename=composer || return 1

  # Only inspect the downloaded binary as root; never load project plugins/scripts.
  COMPOSER_ALLOW_SUPERUSER=1 "$php_binary" "$temporary_directory/composer" \
    --no-plugins --no-scripts --version || return 1

  install -d -m 0755 "$(dirname "$destination")" || return 1
  install -m 0755 "$temporary_directory/composer" "$destination"
)

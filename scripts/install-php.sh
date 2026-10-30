#!/usr/bin/env bash
# Install a chosen PHP major.minor and deployment extensions from Ondrej's PPA.
#
# Usage: sudo ./install-php.sh VERSION [--require-all]
# Example: sudo ./install-php.sh 8.4
# Requires root, Ubuntu/systemd, APT/network access, common.sh, lib/packages.sh,
# lib/php.sh, and lib/composer.sh. VERSION is required (e.g. 7.4, 8.3, 8.4).
# Availability depends on the PPA's Ubuntu release/architecture support. No hardcoded version
# allowlist. The PPA can also update other installed PHP versions/shared packages.
#
# Installs repository-management tools, registers ppa:ondrej/php if no enabled
# binary source exists using add-apt-repository (including signing-key setup).
# Refreshes indexes and installs versioned CLI/FPM/common plus curl, git, unzip,
# and acl. Installs upstream Composer to /usr/local/bin/composer after verifying its installer
# checksum. Reruns refresh Composer to the compatible stable release; any distro
# /usr/bin/composer is left intact. Verification uses the requested PHP CLI.
# Installs the requested extension set below plus Laravel baseline modules.
# Core/bundled modules are detected from the selected CLI/FPM, with pcntl checked
# only in CLI. Missing modules resolve to available versioned packages, including
# mysql, pgsql, sqlite3, odbc, xml, common, and CLI bundles. No unversioned PHP
# extension fallback, PECL compilation, or guessed extension .ini directives.
# Package defaults enable installed extensions, including Xdebug. This script
# does not tune or disable Xdebug for production; configure that separately.
#
# Verifies the selected CLI version, rechecks CLI/FPM module lists, and reports
# missing extensions per SAPI. Missing modules are reported without failing by
# default; --require-all returns nonzero for an incomplete extension set.
# Installation/validation/service failures always fail. A missing loaded module
# may be unavailable from APT or disabled in existing version-specific conf.d.
# Validates the FPM configuration, enables/starts and reloads that version's
# service so newly installed extensions are available to existing pools.
#
# Reruns upgrade repository candidates and recheck modules. Existing config is
# preserved, so manually disabled extensions are reported rather than forced on.
# Other FPM pools/sites are not migrated; package scripts may restart services
# or change automatic CLI alternatives. No explicit default-version switch,
# php.ini tuning, nginx/database installation, site creation, or reboot.
# Completed package/repository changes remain after failure. No interactive input.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"
source "$(dirname "$0")/lib/php.sh"
source "$(dirname "$0")/lib/composer.sh"

usage='Usage: install-php.sh VERSION [--require-all]'
[[ $# == 1 || ( $# == 2 && $2 == --require-all ) ]] || fail "$usage"
[[ $1 =~ ^[0-9]+\.[0-9]+$ ]] || fail "$usage"
php_version=$1
require_all=false
if [[ ${2:-} == --require-all ]]; then
  require_all=true
fi

require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-php "$php_version" "require_all=$require_all"

refresh_packages
install_packages ca-certificates software-properties-common

if php_ppa_configured; then
  echo 'Ondrej PHP PPA is already configured; skipping repository registration.'
else
  echo 'Registering the Ondrej PHP PPA (contacting Launchpad)...'
  DEBIAN_FRONTEND=noninteractive add-apt-repository --yes --no-update ppa:ondrej/php
  refresh_packages
fi

install_packages \
  "php$php_version-cli" "php$php_version-fpm" "php$php_version-common" \
  curl git unzip acl

php_binary=/usr/bin/php$php_version
fpm_binary=/usr/sbin/php-fpm$php_version
installed_version=$("$php_binary" -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')
[[ $installed_version == "$php_version" ]] ||
  fail 'Installed CLI version does not match the request.'

mapfile -t extensions < <(php_deployment_extensions)
cli_modules=$("$php_binary" -m | normalize_php_modules)
fpm_modules=$("$fpm_binary" -m | normalize_php_modules)
packages=()
declare -A selected_packages=()

for extension in "${extensions[@]}"; do
  if grep -qxF "$extension" <<< "$cli_modules" &&
     {
       [[ $extension == pcntl ]] || grep -qxF "$extension" <<< "$fpm_modules"
     }; then
    continue
  fi

  if package=$(php_extension_package "$php_version" "$extension"); then
    if [[ -z ${selected_packages[$package]:-} ]]; then
      packages+=("$package")
      selected_packages[$package]=1
    fi
  else
    echo "No package candidate for $extension on PHP $php_version; will verify final module availability." >&2
  fi
done

if (( ${#packages[@]} > 0 )); then
  install_packages "${packages[@]}"
fi

cli_modules=$("$php_binary" -m | normalize_php_modules)
fpm_modules=$("$fpm_binary" -m | normalize_php_modules)
missing=()

for extension in "${extensions[@]}"; do
  if ! grep -qxF "$extension" <<< "$cli_modules"; then
    missing+=("CLI:$extension")
  fi
  if [[ $extension != pcntl ]] && ! grep -qxF "$extension" <<< "$fpm_modules"; then
    missing+=("FPM:$extension")
  fi
done

"$fpm_binary" -t
systemctl enable --now "php$php_version-fpm"
systemctl reload "php$php_version-fpm"
"$php_binary" --version
install_composer "$php_binary"

report_php_extensions "$php_version" "$require_all" "${missing[@]}"

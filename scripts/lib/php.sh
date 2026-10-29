#!/usr/bin/env bash
# PHP extension/package resolution helpers. Source after common.sh/packages.sh.
# No host changes occur on source. php_extension_package VERSION EXTENSION
# prints the first available versioned package (dedicated, then known bundle),
# or returns nonzero. The installer first checks actual loaded modules so built-in
# extensions do not require artificial packages. Never fall back to unversioned
# extension metapackages, which may install a different PHP version.
# normalize_php_modules reads php -m output, lowercases names, and maps Zend
# OPcache to opcache for comparison; headings and blank lines are discarded.

php_package_available() {
  local candidate

  candidate=$(LC_ALL=C apt-cache policy "$1" | awk '/Candidate:/ {print $2}')
  [[ -n $candidate && $candidate != '(none)' ]]
}

php_extension_package() {
  local version=$1
  local extension=$2
  local bundle package

  case $extension in
    mysqli|pdo_mysql)
      bundle=mysql
      ;;
    odbc|pdo_odbc)
      bundle=odbc
      ;;
    pdo_pgsql|pgsql)
      bundle=pgsql
      ;;
    pdo_sqlite|sqlite3)
      bundle=sqlite3
      ;;
    dom|xml|simplexml|xmlreader|xmlwriter|xsl)
      bundle=xml
      ;;
    pcntl)
      bundle=cli
      ;;
    calendar|ctype|dba|exif|fileinfo|ftp|gettext|iconv|pdo|phar|posix|shmop|sockets|sysvmsg|sysvsem|sysvshm|tokenizer)
      bundle=common
      ;;
    *)
      bundle=$extension
      ;;
  esac

  for package in "php$version-$extension" "php$version-$bundle"; do
    if php_package_available "$package"; then
      printf '%s\n' "$package"
      return
    fi
  done

  return 1
}

normalize_php_modules() {
  awk '
    /^\[/ || /^[[:space:]]*$/ {next}
    {
      name=tolower($0)
      sub(/\r$/, "", name)
    }
    name == "zend opcache" {name="opcache"}
    {print name}
  ' | sort -u
}

# Report final missing CLI/FPM modules. Arguments: VERSION REQUIRE_ALL [MISSING...].
# Default callers pass false: a partial extension set is a successful install.
# Strict callers pass true: report the same details, then return nonzero.
report_php_extensions() {
  local version=$1
  local require_all=$2
  shift 2

  if (( $# == 0 )); then
    echo "PHP $version installed; all requested CLI/FPM extensions verified (pcntl is CLI-only)."
    return
  fi

  echo "PHP $version installed with missing extensions:"
  printf '  %s\n' "$@"
  echo 'These modules are unavailable or not enabled; inspect APT availability and version-specific conf.d settings.'

  if [[ $require_all == true ]]; then
    return 1
  fi
}

# Print the shared deployment extension baseline, one module per line.
php_deployment_extensions() {
  local -a extensions=(
    bcmath bz2 calendar curl dba exif ftp gd gmp igbinary imagick intl ldap
    mbstring mongodb mysqli odbc opcache pcntl pdo_mysql pdo_odbc pdo_pgsql
    pdo_sqlite redis soap shmop sockets sqlite3 sysvmsg sysvsem sysvshm xdebug xsl zip
    ctype dom fileinfo filter hash iconv json openssl pdo session simplexml
    tokenizer xml xmlreader xmlwriter
  )

  printf '%s\n' "${extensions[@]}"
}

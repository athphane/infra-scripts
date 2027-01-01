#!/usr/bin/env bash
# PHP extension/package resolution helpers. Source after common.sh/packages.sh.
# No host changes occur on source. php_extension_package VERSION EXTENSION
# prints the first available versioned package (dedicated, then known bundle),
# or returns nonzero. The installer first checks actual loaded modules so built-in
# extensions do not require artificial packages. Never fall back to unversioned
# extension metapackages, which may install a different PHP version.
# normalize_php_modules reads php -m output, lowercases names, and maps Zend
# OPcache to opcache for comparison; headings and blank lines are discarded.

# List matching files once. "ppa" and "sury" select enabled binary sources.
# "legacy" also includes deb-src. "other" protects mixed files during migration.
# An optional APT directory lets tests use fixtures without reading host config.
php_source_files() {
  local kind=$1 apt_directory=${2:-/etc/apt}
  local file
  local -a source_files=()

  for file in "$apt_directory/sources.list" \
    "$apt_directory/sources.list.d/"*.list \
    "$apt_directory/sources.list.d/"*.sources; do
    [[ -f $file ]] && source_files+=("$file")
  done

  (( ${#source_files[@]} > 0 )) || return 0

  awk -v kind="$kind" '
    function inspect(uri, binary, enabled) {
      if (uri ~ /^https?:\/\/ppa\.launchpad(content)?\.net\/ondrej\/php\/ubuntu\/?$/) {
        if (enabled && (kind == "legacy" || (kind == "ppa" && binary))) {
          matches[FILENAME]=1
        }
      } else {
        if (kind == "other") matches[FILENAME]=1
        if (kind == "sury" && binary && enabled && uri ~ /^https?:\/\/packages\.sury\.org\/php\/?$/) {
          matches[FILENAME]=1
        }
      }
    }

    BEGIN {RS=""}
    {
      # Unfold deb822 continuation lines before examining fields.
      if (FILENAME ~ /\.sources$/) {
        gsub(/\n[ \t]+/, " ")
      }

      count=split($0, lines, "\n")
      types=""
      uris=""
      enabled="yes"

      for (i=1; i<=count; i++) {
        line=lines[i]
        sub(/\r$/, "", line)
        sub(/[ \t]*#.*/, "", line)

        if (FILENAME ~ /\.sources$/) {
          field=line
          sub(/:.*/, "", field)
          field=tolower(field)
          sub(/^[^:]*:[ \t]*/, "", line)
          sub(/[ \t]+$/, "", line)

          if (field == "types") types=line
          if (field == "uris") uris=line
          if (field == "enabled") enabled=tolower(line)
        } else if (line ~ /^[ \t]*deb(-src)?[ \t]+/) {
          binary=(line ~ /^[ \t]*deb[ \t]+/)
          sub(/^[ \t]*deb(-src)?[ \t]+/, "", line)
          sub(/^\[[^]]*\][ \t]+/, "", line)
          split(line, parts, /[ \t]+/)
          inspect(parts[1], binary, 1)
        }
      }

      if (uris != "") {
        binary=(types ~ /(^|[ \t])deb([ \t]|$)/)
        uri_count=split(uris, parts, /[ \t]+/)
        for (i=1; i<=uri_count; i++) {
          inspect(parts[i], binary, enabled !~ /^(no|false|0)$/)
        }
      }
    }
    END {for (file in matches) print file}
  ' "${source_files[@]}"
}

php_ppa_configured() {
  [[ -n $(php_source_files ppa "${1:-/etc/apt}") ]]
}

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

# Print the shared production deployment extension baseline, one module per line.
# Xdebug is opt-in and is not required by installation or health checks.
php_deployment_extensions() {
  local -a extensions=(
    bcmath bz2 calendar curl dba exif ftp gd gmp igbinary imagick intl ldap
    mbstring mongodb mysqli odbc opcache pcntl pdo_mysql pdo_odbc pdo_pgsql
    pdo_sqlite redis soap shmop sockets sqlite3 sysvmsg sysvsem sysvshm xsl zip
    ctype dom fileinfo filter hash iconv json openssl pdo session simplexml
    tokenizer xml xmlreader xmlwriter
  )

  printf '%s\n' "${extensions[@]}"
}

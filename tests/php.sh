#!/usr/bin/env bash
# Verify PHP package resolution against mocked old/new repository inventories.
# No packages, repositories, or services are changed.

set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib/php.sh
source "$repo_dir/scripts/lib/php.sh"

apt-cache() {
  case $2 in
    php7.4-json|php7.4-common|php7.4-cli|php7.4-mysql|\
    php8.4-mysql|php8.4-odbc|php8.4-pgsql|php8.4-sqlite3|php8.4-xml|php8.4-redis)
      echo '  Candidate: 1.0'
      ;;
    *)
      echo '  Candidate: (none)'
      ;;
  esac
}

[[ $(php_extension_package 7.4 json) == php7.4-json ]]
[[ $(php_extension_package 7.4 calendar) == php7.4-common ]]
[[ $(php_extension_package 7.4 pcntl) == php7.4-cli ]]
[[ $(php_extension_package 7.4 pdo_mysql) == php7.4-mysql ]]
[[ $(php_extension_package 8.4 mysqli) == php8.4-mysql ]]
[[ $(php_extension_package 8.4 pdo_odbc) == php8.4-odbc ]]
[[ $(php_extension_package 8.4 pdo_pgsql) == php8.4-pgsql ]]
[[ $(php_extension_package 8.4 pdo_sqlite) == php8.4-sqlite3 ]]
[[ $(php_extension_package 8.4 xsl) == php8.4-xml ]]
[[ $(php_extension_package 8.4 dom) == php8.4-xml ]]
[[ $(php_extension_package 8.4 redis) == php8.4-redis ]]
if php_extension_package 5.6 mongodb; then
  echo 'Unavailable extension unexpectedly resolved.' >&2
  exit 1
fi
if php_extension_package 8.5 redis; then
  echo 'Resolver selected a package from another PHP version.' >&2
  exit 1
fi

modules=$(printf '[PHP Modules]\nPDO\njson\n\n[Zend Modules]\nZend OPcache\n' | normalize_php_modules)
[[ $modules == $'json\nopcache\npdo' ]]

for arguments in '' '8' '8.4.1' '8.4 --unknown'; do
  # Intentional splitting exercises argument lists, never shell evaluation.
  # shellcheck disable=SC2086
  if bash "$repo_dir/scripts/install-php.sh" $arguments >/dev/null 2>&1; then
    echo "Invalid PHP arguments accepted: $arguments" >&2
    exit 1
  fi
done

# Partial extension sets succeed by default and fail only in strict mode.
report=$(report_php_extensions 8.4 false CLI:mongodb FPM:mongodb)
[[ $report == *CLI:mongodb* && $report == *FPM:mongodb* ]]
if report_php_extensions 8.4 true CLI:mongodb >/dev/null; then
  echo 'Strict mode accepted a missing extension.' >&2
  exit 1
fi
report_php_extensions 8.4 true >/dev/null

echo 'PHP package mapping, module normalization, and argument checks passed.'

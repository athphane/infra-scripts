#!/usr/bin/env bash
# Update one enabled PHP site created by site.sh.
# Usage: sudo ./scripts/set-upload-limit.sh DOMAIN [FILE_SIZE_MIB]
# Defaults to 32 MiB per file plus 1 MiB for multipart overhead.

source "$(dirname "$0")/common.sh"

[[ $# -ge 1 && $# -le 2 ]] || fail 'Usage: set-upload-limit.sh DOMAIN [FILE_SIZE_MIB]'
host=$1
size=${2-32}
validate_domain "$host"
[[ $size =~ ^[1-9][0-9]{0,5}$ ]] || fail 'Use a positive whole number of MiB (up to 999999).'
body=$((size + 1))

run_start set-upload-limit "$host" "file_mib=$size"
config=/etc/nginx/sites-available/$host
[[ -f $config && ! -L $config && /etc/nginx/sites-enabled/$host -ef $config ]] ||
  fail 'Expected an enabled site. Use its primary domain.'

# Follow the configured socket, since the CLI may use a different PHP version.
socket=$(awk '$1 == "fastcgi_pass" {print $2}' "$config")
[[ $socket =~ ^unix:/run/php/infra-([a-z][a-z0-9_]{0,30})\.sock\;$ ]] ||
  fail 'Expected one site.sh PHP socket.'
owner=${BASH_REMATCH[1]}

shopt -s nullglob
pools=(/etc/php/*/fpm/pool.d/infra-"$owner".conf)
[[ ${#pools[@]} == 1 ]] || fail "Expected exactly one PHP-FPM pool for $owner."
pool=${pools[0]}
version=${pool%/fpm/pool.d/*}
version=${version##*/}
[[ $version =~ ^[0-9]+\.[0-9]+$ && -f $pool && ! -L $pool ]] ||
  fail 'Unsupported PHP-FPM pool path.'
[[ $(awk '/^[[:space:]]*\[/ {print}' "$pool") == "[$owner]" &&
   $(awk '$1 == "listen" {print $3}' "$pool") == "/run/php/infra-$owner.sock" ]] ||
  fail 'Pool name or listen socket does not match the site.'

"php-fpm$version" -t
nginx -t

# Keep backups outside both services' config globs.
work=$(mktemp -d "${run_directory%/runs}/upload-$host.XXXXXX")
rollback=false
reloading=false

run_cleanup() {
  if [[ $rollback == true ]]; then
    echo "Restoring original files from $work" >&2
    local failed=false
    cp -p -- "$work/pool.conf" "$pool" || failed=true
    cp -p -- "$work/nginx.conf" "$config" || failed=true

    if [[ $reloading == true ]]; then
      "php-fpm$version" -t && systemctl reload "php$version-fpm" || failed=true
      nginx -t && systemctl reload nginx || failed=true
    fi
    [[ $failed == false ]] || fail "Recovery incomplete. Inspect both services and $work."
  fi

  rm -f -- "$work/pool.new" "$work/nginx.new"
  if [[ ! -f $work/pool.conf ]]; then
    rmdir "$work"
  fi
}

awk -v limit="${body}m" '
  $1 == "client_max_body_size" {
    if (++count > 1 || $2 !~ /^[0-9]+[kKmMgG]?;$/) exit 1
    sub(/[0-9]+[kKmMgG]?;/, limit ";")
  }
  {print}
  END {if (count != 1) exit 1}
' "$config" > "$work/nginx.new" || fail 'Expected one numeric nginx body limit.'

awk -v size="$size" -v body="$body" '
  BEGIN {
    upload = "php_admin_value[upload_max_filesize] = " size "M"
    post = "php_admin_value[post_max_size] = " body "M"
  }
  /^[[:space:]]*php_(admin_)?value\[upload_max_filesize\][[:space:]]*=/ {
    if (!seen_upload++) print upload
    next
  }
  /^[[:space:]]*php_(admin_)?value\[post_max_size\][[:space:]]*=/ {
    if (!seen_post++) print post
    next
  }
  {print}
  END {
    if (!seen_upload) print upload
    if (!seen_post) print post
  }
' "$pool" > "$work/pool.new"

if cmp -s "$work/pool.new" "$pool" && cmp -s "$work/nginx.new" "$config"; then
  echo "$host already allows $size MiB per file."
  exit 0
fi

cp -p -- "$pool" "$work/pool.conf"
cp -p -- "$config" "$work/nginx.conf"
echo "Backups: $work"

rollback=true
cat "$work/pool.new" > "$pool"
cat "$work/nginx.new" > "$config"
"php-fpm$version" -t
nginx -t

reloading=true
systemctl reload "php$version-fpm"
systemctl reload nginx
rollback=false

echo "$host now allows $size MiB per file and $body MiB per request."

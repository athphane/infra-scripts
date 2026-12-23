#!/usr/bin/env bash
# Update enabled PHP sites created by site.sh.
# Usage: sudo ./scripts/set-upload-limit.sh DOMAIN|--all [FILE_SIZE_MIB] [--dry-run]
# Defaults to 32 MiB per file plus 1 MiB for multipart overhead.

source "$(dirname "$0")/common.sh"

dry_run=false
args=()
for arg in "$@"; do
  if [[ $arg == --dry-run ]]; then
    dry_run=true
  else
    args+=("$arg")
  fi
done
set -- "${args[@]}"

[[ $# -ge 1 && $# -le 2 ]] || fail 'Usage: set-upload-limit.sh DOMAIN|--all [FILE_SIZE_MIB] [--dry-run]'
target=$1
size=${2-32}
[[ $target == --all ]] || validate_domain "$target"
[[ $size =~ ^[1-9][0-9]{0,5}$ ]] || fail 'Use a positive whole number of MiB (up to 999999).'
body=$((size + 1))

if [[ $dry_run == true ]]; then
  require_root
  echo "Dry run for $size MiB per file and $body MiB per request."
else
  run_start set-upload-limit "${target#--}" "file_mib=$size"
  # Single-site and bulk updates touch the same services and may overlap.
  exec {upload_lock}> "$run_directory/upload-limits.lock"
  flock -n "$upload_lock" || fail 'Another upload limit update is running.'
fi

shopt -s nullglob
hosts=()
if [[ $target == --all ]]; then
  for enabled in /etc/nginx/sites-enabled/*; do
    [[ -f $enabled ]] || continue
    sockets=$(awk '$1 == "fastcgi_pass" {print $2}' "$enabled")
    [[ $sockets == *unix:/run/php/infra-* ]] || continue

    host=${enabled##*/}
    validate_domain "$host"
    hosts+=("$host")
  done
else
  hosts+=("$target")
fi

if (( ${#hosts[@]} == 0 )); then
  echo 'No enabled PHP sites managed by site.sh found.'
  exit 0
fi

# Stage every site before touching live files. Keep the originals outside
# both services' config globs so they remain usable after a failed reload.
if [[ $dry_run == true ]]; then
  root=$(mktemp -d)
  trap 'rm -rf -- "$root"' EXIT
else
  root=$(mktemp -d "${run_directory%/runs}/upload-${target#--}.XXXXXX")
fi

changes=0
declare -A files=() versions=() owners=()
rollback=false
reloading=false

run_cleanup() {
  local failed=false file version
  if [[ $rollback == true ]]; then
    echo "Restoring original files from $root" >&2
    for file in "${!files[@]}"; do
      cp -p -- "$file.conf" "${files[$file]}" || failed=true
    done

    if [[ $reloading == true ]]; then
      for version in "${!versions[@]}"; do
        "php-fpm$version" -t && systemctl reload "php$version-fpm" || failed=true
      done
      nginx -t && systemctl reload nginx || failed=true
    fi
    [[ $failed == false ]] || fail "Recovery incomplete. Inspect services and $root."
  fi

  find "$root" -name '*.new' -type f -delete
  find "$root" -depth -type d -empty -delete
}

# Older pools inherit the FPM default, which can differ from the CLI value.
declare -A fpm_uploads=()

preview_change() {
  local host=$1 pool=$2 version=$3 current inherited=''

  current=$(awk '
    /^[[:space:]]*php_(admin_)?value\[upload_max_filesize\][[:space:]]*=/ {
      admin = ($0 ~ /^[[:space:]]*php_admin_value/)
      sub(/^[^=]*=[[:space:]]*/, "")
      sub(/[[:space:]]*;.*/, "")
      gsub(/["[:space:]]/, "")
      if (admin) override = $0
      else value = $0
    }
    END {print (override != "" ? override : value)}
  ' "$pool")

  if [[ -z $current ]]; then
    if [[ ! -v fpm_uploads[$version] ]]; then
      fpm_uploads[$version]=$(
        "php-fpm$version" -i 2>/dev/null |
          awk '$1 == "upload_max_filesize" && $2 == "=>" {print $3}'
      ) || fpm_uploads[$version]=''
    fi
    current=${fpm_uploads[$version]:-unknown}
    inherited=' (inherited)'
  fi

  if [[ $current =~ ^([0-9]+)[mM]$ ]]; then
    current="${BASH_REMATCH[1]} MiB"
  fi
  echo "Would update $host (PHP $version) — $current$inherited → $size MiB per file"
}

stage_site() {
  local host=$1 work=$root config socket owner pools pool version
  if [[ $target == --all ]]; then
    work=$root/$host
    mkdir "$work"
  fi

  config=/etc/nginx/sites-available/$host
  [[ -f $config && ! -L $config && /etc/nginx/sites-enabled/$host -ef $config ]] ||
    fail 'Expected an enabled site. Use its primary domain.'

  # Follow the configured socket, since the CLI may use a different PHP version.
  socket=$(awk '$1 == "fastcgi_pass" {print $2}' "$config")
  [[ $socket =~ ^unix:/run/php/infra-([a-z][a-z0-9_]{0,30})\.sock\;$ ]] ||
    fail 'Expected one site.sh PHP socket.'
  owner=${BASH_REMATCH[1]}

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

  [[ ! -v owners[$owner] ]] || fail "Multiple sites reference the same pool for $owner."
  owners[$owner]=$host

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
    return 0
  fi

  changes=$((changes + 1))
  if [[ $dry_run == true ]]; then
    preview_change "$host" "$pool" "$version"
    return 0
  fi

  cp -p -- "$pool" "$work/pool.conf"
  cp -p -- "$config" "$work/nginx.conf"
  files[$work/pool]=$pool
  files[$work/nginx]=$config
  versions[$version]=1
  echo "Prepared $host (PHP $version)"
}

validate_services() {
  local version
  for version in "${!versions[@]}"; do
    "php-fpm$version" -t
  done
  nginx -t
}

for host in "${hosts[@]}"; do
  stage_site "$host"
done

if [[ $dry_run == true ]]; then
  echo "Would update $changes of ${#hosts[@]} site(s)."
  exit 0
fi

if (( changes == 0 )); then
  exit 0
fi

echo "Backups: $root"
validate_services
rollback=true
for file in "${!files[@]}"; do
  cat "$file.new" > "${files[$file]}"
done
validate_services

reloading=true
for version in "${!versions[@]}"; do
  systemctl reload "php$version-fpm"
done
systemctl reload nginx
rollback=false

echo "Updated $changes site(s) to $size MiB per file and $body MiB per request."

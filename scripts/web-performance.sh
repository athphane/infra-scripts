#!/usr/bin/env bash
# Enable origin HTTP/2, Brotli and public static asset caching, and tune FPM OPcache.
# Usage: sudo ./web-performance.sh PHP_VERSION DOMAIN [DOMAIN...]
# Requires installed matching Brotli modules (install-nginx-brotli.sh), NGINX
# 1.29.3+ with HTTP/2, installed OPcache, the compiled infra binary, and existing PHP site configs.
# Global HTTP/2/compression apply to every site. Static caching is opt-in per
# named site: one year only for hashed /build/assets files; one hour for other
# build/css/js/fonts/images files. App responses, uploads and 404s are not cached.
# OPcache settings affect every pool of the selected PHP version. Timestamp and
# permission checks stay enabled; CLI configuration is unchanged. FPM Xdebug is
# disabled. Backs up config and restores it if validation/reload fails.

source "$(dirname "$0")/common.sh"

[[ $# -ge 2 && $1 =~ ^[0-9]+\.[0-9]+$ ]] ||
  fail 'Usage: web-performance.sh PHP_VERSION DOMAIN [DOMAIN...]'
version=$1
shift
domains=("$@")
require_root
run_start web-performance server "php=$version" "domains=${domains[*]}"
helper=$(infra_binary)

for domain in "${domains[@]}"; do
  validate_domain "$domain"
  [[ -f /etc/nginx/sites-available/$domain &&
     /etc/nginx/sites-enabled/$domain -ef /etc/nginx/sites-available/$domain ]] ||
    fail "Expected an enabled site: $domain"
done

[[ -f /usr/lib/nginx/modules/ngx_http_brotli_filter_module.so &&
   -f /usr/lib/nginx/modules/ngx_http_brotli_static_module.so ]] ||
  fail 'Install matching Brotli modules using install-nginx-brotli.sh first.'
fpm_modules=$("php-fpm$version" -m)
grep -qx 'Zend OPcache' <<< "$fpm_modules" || fail 'FPM OPcache is not loaded.'
nginx -t
"php-fpm$version" -t

backup=$(mktemp -d /root/web-performance.XXXXXX)
echo "Configuration backup: $backup"
paths=(/etc/nginx/nginx.conf /etc/nginx/conf.d/infra-performance.conf
  /etc/nginx/infra-modules/brotli.conf /etc/nginx/snippets/infra-static-assets.conf
  "/etc/php/$version/fpm/conf.d/99-infra-performance.ini")
for domain in "${domains[@]}"; do
  paths+=("/etc/nginx/sites-available/$domain")
done
for path in "${paths[@]}"; do
  [[ ! -L $path ]] || fail "Refusing symlinked managed file: $path"
  if [[ -e $path ]]; then
    cp -a --parents "$path" "$backup/"
  fi
done

committed=false
run_cleanup() {
  [[ $committed == false ]] || return 0
  local path
  for path in "${paths[@]}"; do
    if [[ -e $backup$path ]]; then
      cp -a "$backup$path" "$path"
    else
      rm -f "$path"
    fi
  done
  nginx -t && systemctl reload nginx
  "php-fpm$version" -t && systemctl reload "php$version-fpm"
}

install -d -m 755 /etc/nginx/infra-modules /etc/nginx/snippets
cat > /etc/nginx/infra-modules/brotli.conf <<'CONF'
load_module /usr/lib/nginx/modules/ngx_http_brotli_filter_module.so;
load_module /usr/lib/nginx/modules/ngx_http_brotli_static_module.so;
CONF
cat > /etc/nginx/conf.d/infra-performance.conf <<'CONF'
# Managed by infra-scripts/web-performance.sh.
http2 on;
brotli on;
brotli_static on;
brotli_comp_level 5;
brotli_min_length 1024;
brotli_types text/plain text/css text/javascript application/javascript
    application/json application/xml image/svg+xml application/wasm;
CONF
"$helper" _tool nginx main /etc/nginx/nginx.conf
"$helper" _tool nginx assets /etc/nginx/snippets/infra-static-assets.conf
for domain in "${domains[@]}"; do
  "$helper" _tool nginx site "/etc/nginx/sites-available/$domain"
done

cat > "/etc/php/$version/fpm/conf.d/99-infra-performance.ini" <<'CONF'
; Shared FPM opcode cache for this PHP version. Keep deploys and users isolated.
opcache.enable=1
opcache.memory_consumption=192
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=40000
opcache.validate_timestamps=1
opcache.revalidate_freq=2
opcache.validate_permission=1
opcache.jit_buffer_size=0
xdebug.mode=off
CONF

nginx -t
"php-fpm$version" -t
systemctl reload "php$version-fpm"
systemctl reload nginx
committed=true
echo 'HTTP/2, Brotli, static caching and FPM OPcache configured.'

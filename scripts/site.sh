#!/usr/bin/env bash
#
# Create an nginx site, optionally with a dedicated user and PHP-FPM pool.
#
# Usage:
#   sudo ./site.sh DOMAIN USER php|static|proxy [direct|tunnel] [PHP_VERSION|UPSTREAM]
#   sudo ./site.sh app.example.com app php
#   sudo ./site.sh app.example.com app php direct 8.4
#   sudo ./site.sh docs.example.com docs static
#   sudo ./site.sh status.example.com status proxy direct http://127.0.0.1:3000
#   sudo ./site.sh private.example.com private php tunnel
#
# Arguments:
#   DOMAIN is checked by common.sh's basic lowercase hostname validator.
#   USER is 1-31 lowercase letters, digits, or underscores, starting with a
#   letter. For proxy sites it is only a validated label; no user is created.
#   Exposure defaults to direct. Supply exposure explicitly to use argument 5.
#   PHP_VERSION defaults to the installed CLI PHP major.minor; it must match
#   digits.digits and have a php-fpmVERSION executable already installed.
#   Proxy UPSTREAM is required and must match http://127.0.0.1:PORT, where PORT
#   has 1-5 digits. Port range and upstream availability are not checked.
#   Static sites ignore a fifth argument.
#
# Requirements:
#   Bash, adjacent common.sh, root, nginx with /etc/nginx/sites-{available,enabled},
#   and systemd. PHP sites also need the selected FPM version and its service.
#   Local-file sites require useradd/usermod, a www-data account, and the normal
#   matching primary group created for a new site user. No packages are installed.
#
# Files, accounts, and services:
#   Refuse existing nginx config paths or symlinks for DOMAIN. PHP also refuses
#   an existing /etc/php/VERSION/fpm/pool.d/infra-USER.conf. PHP/static refuse an
#   existing USER account or /srv/www/DOMAIN directory.
#
#   PHP/static: create USER with a Bash shell and home, chmod /home/USER to 750,
#   and create /srv/www/DOMAIN, public, and logs as USER:USER with mode 750.
#   Create tmp and tmp/sessions with mode 700. Add www-data to USER's group for
#   nginx read access. Application files are not created; deploy them as USER.
#
#   PHP: write the pool file above, running as USER:USER with socket
#   /run/php/infra-USER.sock owned by www-data:www-data (0660). Use ondemand
#   workers, max_children=10, process_idle_timeout=10s, max_requests=500, and
#   allow only .php execution. Set open_basedir to the site directory, upload
#   and system temp paths to tmp, sessions to tmp/sessions, session GC
#   probability to 1, and error logging to logs/php-error.log. Validate FPM,
#   enable/start phpVERSION-fpm, then reload it. open_basedir is not a sandbox.
#
#   All types: write /etc/nginx/sites-available/DOMAIN and symlink it into
#   sites-enabled. Validate nginx and reload it. Set server_name to DOMAIN,
#   client_max_body_size to 32m, and access/error logs to
#   /var/log/nginx/DOMAIN.{access,error}.log. Deny dot-path access except paths
#   matching the .well-known/ exception. No log rotation is installed.
#
# Request handling:
#   direct: listen on port 80 (IPv4; no explicit IPv6 listener), without TLS.
#   tunnel: listen on 127.0.0.1:8080; tell PHP HTTPS is on and proxies that the
#   forwarded scheme is https. Configure the connector separately with DOMAIN
#   as the HTTP Host header and enforce HTTPS at the edge. No real-IP trust or
#   connector setup is performed.
#
#   PHP: serve public/, index index.php/index.html, and route missing paths to
#   index.php with the query string. Only existing .php files reach the pool;
#   pass realpath-based SCRIPT_FILENAME and DOCUMENT_ROOT via FastCGI.
#   Static: serve public/ with index.html; missing paths return 404; deny .php.
#   Proxy: forward / over HTTP/1.1 with Host, peer-address X-Real-IP and
#   X-Forwarded-For, scheme X-Forwarded-Proto, and Upgrade/Connection headers.
#   Does not start the upstream application or create a site directory.
#
# Completion, reruns, and failures:
#   Print the nginx config path and site type/exposure. PHP/static also print
#   deployment ownership and document root. This is creation-only, not an
#   update operation. Failures leave already-created users, directories, pool
#   files, and service changes. If nginx -t fails, remove only the new enabled
#   symlink, retaining the available config for inspection; there is no general
#   rollback. Run sequentially and inspect partial state before retrying.
#   DNS, certificates, databases, deployments, workers, and firewall changes
#   are separate tasks. Use https.sh for certificates on direct sites.

source "$(dirname "$0")/common.sh"

[[ $# -ge 3 && $# -le 5 ]] ||
  fail 'Usage: site.sh DOMAIN USER php|static|proxy [direct|tunnel] [PHP_VERSION|UPSTREAM]'
validate_domain "$1"
validate_name "$2"

host=$1
owner=$2
kind=$3
exposure=${4:-direct}

[[ $kind == php || $kind == static || $kind == proxy ]] ||
  fail 'Type must be php, static, or proxy.'
[[ $exposure == direct || $exposure == tunnel ]] || fail 'Exposure must be direct or tunnel.'
require_root

run_start site "$host" \
  "owner=$owner" "kind=$kind" "exposure=$exposure"

config=/etc/nginx/sites-available/$host
[[ ! -e $config &&
   ! -L $config &&
   ! -e /etc/nginx/sites-enabled/$host &&
   ! -L /etc/nginx/sites-enabled/$host ]] || fail 'Site already exists; edit its config directly.'

base=/srv/www/$host

if [[ $kind == php ]]; then
  version=${5:-$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')}
  [[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Invalid PHP version.'
  run_options+=("php_version=$version")
  command -v "php-fpm$version" >/dev/null || fail 'Install the requested PHP-FPM version first.'

  pool=/etc/php/$version/fpm/pool.d/infra-$owner.conf
  [[ ! -e $pool ]] || fail 'Pool already exists.'
elif [[ $kind == proxy ]]; then
  upstream=${5:-}
  [[ $upstream =~ ^http://127\.0\.0\.1:[0-9]{1,5}$ ]] ||
    fail 'Specify an upstream such as http://127.0.0.1:3000.'
  run_options+=("upstream=$upstream")
fi

if [[ $kind != proxy ]]; then
  ! id "$owner" &>/dev/null || fail 'Use a new, dedicated site user.'
  [[ ! -e $base ]] || fail 'Site directory already exists.'

  useradd --create-home --shell /bin/bash "$owner"
  chmod 750 "/home/$owner"
  install -d -m 750 -o "$owner" -g "$owner" \
    "$base" "$base/public" "$base/logs"
  install -d -m 700 -o "$owner" -g "$owner" \
    "$base/tmp" "$base/tmp/sessions"
  usermod -aG "$owner" www-data
fi

if [[ $kind == php ]]; then
  cat > "$pool" <<CONF
[$owner]
user = $owner
group = $owner
listen = /run/php/infra-$owner.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
pm = ondemand
pm.max_children = 10
pm.process_idle_timeout = 10s
pm.max_requests = 500
security.limit_extensions = .php
php_admin_value[open_basedir] = $base/
php_admin_value[upload_tmp_dir] = $base/tmp
php_admin_value[sys_temp_dir] = $base/tmp
php_admin_value[session.save_path] = $base/tmp/sessions
php_admin_value[session.gc_probability] = 1
php_admin_value[error_log] = $base/logs/php-error.log
php_admin_flag[log_errors] = on
CONF

  "php-fpm$version" -t
  systemctl enable --now "php$version-fpm"
  systemctl reload "php$version-fpm"
fi

scheme='$scheme'
listen='80'

if [[ $exposure == tunnel ]]; then
  scheme=https
  listen='127.0.0.1:8080'
fi

{
  cat <<CONF
server {
    listen $listen;
    server_name $host;
    client_max_body_size 32m;
    access_log /var/log/nginx/$host.access.log;
    error_log /var/log/nginx/$host.error.log;
    location ~ /\\.(?!well-known/) {
        deny all;
    }
CONF
  if [[ $kind == proxy ]]; then
    cat <<CONF
    location / {
        proxy_pass $upstream;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
CONF
  else
    echo "    root $base/public;"
    if [[ $kind == php ]]; then
      cat <<CONF
    index index.php index.html;
    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    location ~ \\.php$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param DOCUMENT_ROOT \$realpath_root;
        fastcgi_pass unix:/run/php/infra-$owner.sock;
CONF
      if [[ $exposure == tunnel ]]; then
        echo '        fastcgi_param HTTPS on;'
      fi

      echo '    }'
    else
      echo '    index index.html;'
      cat <<'CONF'
    location / {
        try_files $uri $uri/ =404;
    }
    location ~ \.php$ {
        deny all;
    }
CONF
    fi
  fi

  echo '}'
} > "$config"

ln -s "$config" "/etc/nginx/sites-enabled/$host"
if ! nginx -t; then
  rm "/etc/nginx/sites-enabled/$host"
  fail "Invalid nginx config; disabled it. Inspect $config before retrying."
fi

systemctl reload nginx
echo "Created $host ($kind, $exposure). Config: $config"

if [[ $kind != proxy ]]; then
  echo "Deploy files as $owner into $base; document root: $base/public"
fi

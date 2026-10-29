#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
[[ $# -ge 3 && $# -le 5 ]] || fail 'Usage: site.sh DOMAIN USER php|static|proxy [direct|tunnel] [PHP_VERSION|UPSTREAM]'
domain "$1"; name "$2"
host=$1; owner=$2; kind=$3; exposure=${4:-direct}
[[ $kind == php || $kind == static || $kind == proxy ]] || fail 'Type must be php, static, or proxy.'
[[ $exposure == direct || $exposure == tunnel ]] || fail 'Exposure must be direct or tunnel.'
root
config=/etc/nginx/sites-available/$host
[[ ! -e $config && ! -L $config && ! -e /etc/nginx/sites-enabled/$host && ! -L /etc/nginx/sites-enabled/$host ]] || fail 'Site already exists; edit its config directly.'
base=/srv/www/$host
if [[ $kind == php ]]; then
  version=${5:-$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')}
  [[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Invalid PHP version.'
  command -v "php-fpm$version" >/dev/null || fail 'Install the requested PHP-FPM version first.'
  pool=/etc/php/$version/fpm/pool.d/infra-$owner.conf
  [[ ! -e $pool ]] || fail 'Pool already exists.'
elif [[ $kind == proxy ]]; then
  upstream=${5:-}
  [[ $upstream =~ ^http://127\.0\.0\.1:[0-9]{1,5}$ ]] || fail 'Specify an upstream such as http://127.0.0.1:3000.'
fi
if [[ $kind != proxy ]]; then
  ! id "$owner" &>/dev/null || fail 'Use a new, dedicated site user.'
  [[ ! -e $base ]] || fail 'Site directory already exists.'
  useradd --create-home --shell /bin/bash "$owner"
  chmod 750 "/home/$owner"
  install -d -m 750 -o "$owner" -g "$owner" "$base" "$base/public" "$base/logs"
  install -d -m 700 -o "$owner" -g "$owner" "$base/tmp" "$base/tmp/sessions"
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
[[ $exposure != tunnel ]] || scheme=https
listen='80'
[[ $exposure != tunnel ]] || listen='127.0.0.1:8080'
{
  cat <<CONF
server {
    listen $listen;
    server_name $host;
    client_max_body_size 32m;
    access_log /var/log/nginx/$host.access.log;
    error_log /var/log/nginx/$host.error.log;
    location ~ /\\.(?!well-known/) { deny all; }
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
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ \\.php$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param DOCUMENT_ROOT \$realpath_root;
        fastcgi_pass unix:/run/php/infra-$owner.sock;
CONF
      [[ $exposure != tunnel ]] || echo '        fastcgi_param HTTPS on;'
      echo '    }'
    else
      echo '    index index.html;'
      echo '    location / { try_files $uri $uri/ =404; }'
      echo '    location ~ \.php$ { deny all; }'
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
[[ $kind == proxy ]] || echo "Deploy files as $owner into $base; document root: $base/public"

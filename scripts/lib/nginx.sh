#!/usr/bin/env bash
# NGINX repository/layout helpers; source after common.sh and nginx-sites.sh.
# No changes when sourced.

nginx_verify_key() {
  local key_file=$1 fingerprints

  fingerprints=$(gpg --batch --show-keys --with-colons "$key_file" |
    awk -F: '$1 == "pub" {primary=1; next} primary && $1 == "fpr" {print $10; primary=0}')

  # Anchor published at https://nginx.org/en/linux_packages.html. The official
  # bundle also contains additional signing keys used during key rotation.
  grep -qxF '573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62' <<< "$fingerprints" ||
    fail 'NGINX signing-key fingerprint mismatch; repository was not changed.'
}

nginx_verify_candidate() {
  local candidate versions

  candidate=$(LC_ALL=C apt-cache policy nginx | awk '/Candidate:/ {print $2}')
  versions=$(LC_ALL=C apt-cache madison nginx | awk -F '|' '
    $3 ~ /https:\/\/nginx\.org\/packages\/ubuntu[[:space:]]/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
      print $2
    }')

  [[ -n $candidate && $candidate != '(none)' ]] &&
    grep -qxF -- "$candidate" <<< "$versions" ||
    fail 'NGINX candidate is not from the official stable Ubuntu repository; inspect apt-cache policy nginx.'
}

nginx_check_modules() {
  local installed modules

  installed=$(dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n')
  modules=$(awk '$1 == "installed" && $2 ~ /^(libnginx-mod-|nginx-module-)/ {print $2}' <<< "$installed")

  [[ -z $modules ]] ||
    fail "Review/remove installed dynamic module packages before switching NGINX repositories: $modules"
}

nginx_check_default_config() {
  local directory=$1 config enabled names name

  config=$directory/sites-available/default
  enabled=$directory/sites-enabled/default

  [[ ! -L $config ]] || fail "Refusing symlinked default configuration: $config"
  if [[ -e $enabled || -L $enabled ]]; then
    [[ -L $enabled && $enabled -ef $config ]] ||
      fail "Default site must link to $config; inspect $enabled."
  fi

  [[ -e $config ]] || return 0
  [[ -f $config ]] || fail "Default configuration is not a regular file: $config"

  names=$(nginx_site_names "$config") || fail "Cannot read server names in $config."
  [[ -n $names ]] || fail "Cannot identify the default server in $config."

  while IFS= read -r name; do
    [[ $name == _ || $name == '""' || $name == "''" ]] ||
      fail "Default configuration contains named sites; move them to separate site files first: $config"
  done <<< "$names"
}

nginx_install_default_config() {
  local directory=$1 config enabled

  nginx_check_default_config "$directory"
  config=$directory/sites-available/default
  enabled=$directory/sites-enabled/default

  cat > "$config" <<'CONF'
# Unmatched hosts must never reach another site's application or certificate.
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;

    return 444;
}

server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;

    ssl_reject_handshake on;
    return 444;
}
CONF
  chmod 644 "$config"

  if [[ ! -L $enabled ]]; then
    ln -s ../sites-available/default "$enabled"
  fi
}

nginx_write_config() {
  local config=$1

  cat > "$config" <<'CONF'
user www-data;
worker_processes auto;
pid /run/nginx.pid;
error_log /var/log/nginx/error.log warn;

events {
    worker_connections 1024;
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    log_format main '$remote_addr - $remote_user [$time_local] "$request" '
                    '$status $body_bytes_sent "$http_referer" '
                    '"$http_user_agent" "$http_x_forwarded_for"';
    access_log /var/log/nginx/access.log main;

    sendfile on;
    keepalive_timeout 65;

    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}
CONF
}

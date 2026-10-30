#!/usr/bin/env bash
#
# Install an Ubuntu server's web stack, MySQL, or Docker using apt.
#
# Usage (run on the target server):
#   sudo ./setup.sh          Install the web stack.
#   sudo ./setup.sh mysql    Install and configure MySQL only.
#   sudo ./setup.sh docker   Install Docker and Compose only.
#
# Requirements:
#   Bash, the complete scripts/ directory, root, Ubuntu (/etc/os-release ID=ubuntu),
#   apt repositories/network access, and systemd. Intended for a fresh server.
#   The literal argument "web" is not accepted; omit arguments for that mode.
#
# Actions:
#   Every mode runs apt-get update, then apt-get install -y. Packages come from
#   configured repositories, except NGINX (official stable repository and pin).
#   Existing packages may be upgraded by apt, and dependencies are installed.
#
#   Default: install nginx, php-fpm, php-cli, php-bcmath, php-curl, php-gd,
#   php-intl, php-mbstring, php-mysql, php-sqlite3, php-xml, php-zip,
#   curl, ca-certificates, git, unzip, acl, certbot, and python3-certbot-nginx.
#   Install checksum-verified upstream Composer in /usr/local/bin/composer using
#   the default PHP CLI (refreshed on reruns). Enable and start nginx.
#   NGINX uses install-nginx.sh, including its backup and compatibility checks.
#   Print a command for checking the CLI PHP version. Package installation may
#   also start services via the packages' own installation scripts.
#
#   mysql: install mysql-server; overwrite
#   /etc/mysql/mysql.conf.d/90-infra-local.cnf with bind-address and
#   mysqlx-bind-address set to 127.0.0.1. Enable/start MySQL, then restart it
#   to apply configuration. Does not create application databases or users.
#
#   docker: install docker.io and docker-compose-v2; enable/start Docker.
#   Print a reminder to bind published Compose ports to loopback. Does not
#   deploy containers, modify user group membership, or enforce port bindings.
#
# Reruns and failures:
#   Reruns repeat package operations and service actions; mysql mode replaces
#   its configuration file and restarts MySQL each time. Failures stop the
#   script without undoing completed installs, file writes, or service changes.
#   Output comes from apt/systemctl and the mode's completion message.
#
# Scope:
#   Does not configure sites, DNS, TLS certificates, SSH, or firewall rules.
#   Does not install a tunnel connector, deploy applications, or harden the OS.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/composer.sh"

[[ $# == 0 || ( $# == 1 && ( $1 == mysql || $1 == docker ) ) ]] ||
  fail 'Usage: setup.sh [mysql|docker]'

require_root

source /etc/os-release
[[ $ID == ubuntu ]] || fail 'This script targets Ubuntu.'

run_start setup "${1:-web}"

apt-get update

case ${1:-web} in
  web)
    bash "$(dirname "$0")/install-nginx.sh"

    apt-get install -y \
      php-fpm \
      php-cli \
      php-bcmath \
      php-curl \
      php-gd \
      php-intl \
      php-mbstring \
      php-mysql \
      php-sqlite3 \
      php-xml \
      php-zip \
      curl \
      ca-certificates \
      git \
      unzip \
      acl

    install_composer /usr/bin/php

    echo 'Web stack installed. Check the PHP version with:' \
      'php -r '\''echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION; '\'''
    ;;
  mysql)
    apt-get install -y mysql-server

    # Keep MySQL local to the server, including its X protocol listener.
    cat > /etc/mysql/mysql.conf.d/90-infra-local.cnf <<'CONF'
[mysqld]
bind-address = 127.0.0.1
mysqlx-bind-address = 127.0.0.1
CONF

    systemctl enable --now mysql
    systemctl restart mysql
    ;;
  docker)
    apt-get install -y docker.io docker-compose-v2

    systemctl enable --now docker

    echo 'Explicitly bind compose ports to loopback, e.g. 127.0.0.1:3000:3000.'
    ;;
esac

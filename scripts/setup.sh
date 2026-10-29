#!/usr/bin/env bash
# Installs the Ubuntu-packaged web stack; does not alter SSH or firewall rules.
source "$(dirname "$0")/common.sh"
[[ $# == 0 || ( $# == 1 && ( $1 == mysql || $1 == docker ) ) ]] || fail 'Usage: setup.sh [mysql|docker]'
root
source /etc/os-release
[[ $ID == ubuntu ]] || fail 'This script targets Ubuntu.'
apt-get update
case ${1:-web} in
  web)
    apt-get install -y nginx php-fpm php-cli php-bcmath php-curl php-gd php-intl php-mbstring php-mysql php-sqlite3 php-xml php-zip composer git unzip acl certbot python3-certbot-nginx
    systemctl enable --now nginx
    echo 'Web stack installed. Check the PHP version with: php -r '\''echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION; '\'''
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

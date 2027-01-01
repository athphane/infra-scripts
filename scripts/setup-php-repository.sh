#!/usr/bin/env bash
# Configure or migrate the PHP repository without requesting a PHP upgrade.
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"
source "$(dirname "$0")/lib/php.sh"
source "$(dirname "$0")/lib/php-repository.sh"

[[ $# == 0 ]] || fail 'Usage: setup-php-repository.sh'
require_ubuntu
run_start setup-php-repository server
setup_php_repository
echo 'PHP repository ready. Check available versions with apt-cache policy php8.4-fpm.'

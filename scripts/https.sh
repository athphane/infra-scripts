#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
[[ $# == 2 ]] || fail 'Usage: https.sh DOMAIN EMAIL'
domain "$1"; root
[[ -f /etc/nginx/sites-enabled/$1 ]] || fail 'Create the direct site first.'
grep -q 'listen 80;' "/etc/nginx/sites-enabled/$1" || fail 'This script is for direct sites only.'
certbot --nginx --non-interactive --agree-tos --redirect -d "$1" -m "$2"
systemctl enable --now certbot.timer

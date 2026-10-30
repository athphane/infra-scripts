#!/usr/bin/env bash
#
# Obtain/configure HTTPS for one existing direct nginx site using Certbot.
#
# Usage:
#   sudo ./https.sh DOMAIN EMAIL
#   Example: sudo ./https.sh app.example.com you@example.com
#
# Requirements:
#   Bash, adjacent common.sh, root, nginx, Certbot's nginx plugin, and systemd's
#   certbot.timer unit (installed by setup.sh's default mode). Create the direct
#   site first. Public DNS and HTTP validation must reach this server on port 80;
#   any published IPv6 address also needs an appropriate nginx IPv6 listener.
#
# Checks and actions:
#   Require exactly two arguments and validate DOMAIN with validate_domain.
#   EMAIL is passed to Certbot without local validation. Require an enabled
#   configuration file at /etc/nginx/sites-enabled/DOMAIN containing the text
#   "listen 80;". This is a textual check, not an nginx configuration parser.
#   Run certbot --nginx for DOMAIN and EMAIL, non-interactively, accepting the
#   CA's terms of service and requesting an HTTP-to-HTTPS redirect. Certbot
#   manages certificate/renewal files under /etc/letsencrypt and edits nginx
#   configuration as needed. Then enable and start certbot.timer for renewal.
#
# Scope and output:
#   Requests only DOMAIN, not aliases or wildcard names. Does not update DNS,
#   open firewall ports, or install dependencies. Tunnel sites are not supported
#   by this helper; configure their HTTPS at the tunnel edge instead. Output is
#   Certbot/systemctl output; there is no separate completion message.
#
# Reruns and failures:
#   Existing certificates and repeat requests are handled by Certbot's defaults;
#   this script does not force renewal. A failure stops subsequent steps without
#   undoing prior changes. For example, a timer failure can leave a successfully
#   configured certificate in place. Check renewal with:
#     sudo certbot renew --dry-run

source "$(dirname "$0")/common.sh"

[[ $# == 2 ]] || fail 'Usage: https.sh DOMAIN EMAIL'

hostname=$1
email=$2

validate_domain "$hostname"
require_root

run_start https "$hostname"

[[ -f /etc/nginx/sites-enabled/$hostname ]] || fail 'Create the direct site first.'
grep -q 'listen 80;' "/etc/nginx/sites-enabled/$hostname" || fail 'This script is for direct sites only.'

certbot --nginx --non-interactive --agree-tos --redirect \
  -d "$hostname" \
  -m "$email"
systemctl enable --now certbot.timer

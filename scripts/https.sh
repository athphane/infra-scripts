#!/usr/bin/env bash
#
# Obtain/configure HTTPS for existing direct nginx sites using Certbot.
#
# Usage:
#   sudo ./https.sh DOMAIN EMAIL [ADDITIONAL_DOMAIN...]
#   Example: sudo ./https.sh app.example.com you@example.com
#   Example: sudo ./https.sh example.com you@example.com admin.example.com
#
# Requirements:
#   Bash, adjacent common.sh, root, nginx, Certbot's nginx plugin, and systemd's
#   certbot.timer unit (installed by setup.sh's default mode). Create the direct
#   site first. Every name must resolve here and allow HTTP validation on port 80;
#   any published IPv6 address also needs an appropriate nginx IPv6 listener.
#
# Checks and actions:
#   Require at least two arguments. Include all literal server_name domains in
#   /etc/nginx/sites-enabled/DOMAIN, plus explicit ADDITIONAL_DOMAIN arguments.
#   Deduplicate and validate every name. EMAIL has no local validation. Each
#   name must appear in an enabled site containing a public port-80 listener.
#   These are textual checks, not a full nginx configuration parser. Run nginx
#   validation before requesting a certificate. Run certbot --nginx for all
#   names and EMAIL, non-interactively, accepting the
#   CA's terms of service and requesting an HTTP-to-HTTPS redirect. Certbot
#   manages certificate/renewal files under /etc/letsencrypt and edits nginx
#   configuration as needed. Name the certificate after DOMAIN and use --expand
#   to support adding names to an existing certificate without forcing renewal.
#   Then enable and start certbot.timer for renewal.
#
# Scope and output:
#   All names share one certificate. Wildcards are not supported. Does not update
#   DNS, open firewall ports, or install dependencies. Tunnel sites are not supported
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
source "$(dirname "$0")/lib/nginx-sites.sh"

[[ $# -ge 2 ]] || fail 'Usage: https.sh DOMAIN EMAIL [ADDITIONAL_DOMAIN...]'

hostname=$1
email=$2
shift 2

requested_names=$(nginx_unique_domains "$hostname" "$@")
require_root

run_start https "$hostname"

config=/etc/nginx/sites-enabled/$hostname
[[ -f $config ]] || fail 'Create the direct site first.'
configured_names=$(nginx_site_names "$config")
grep -qxF -- "$hostname" <<< "$configured_names" ||
  fail "The primary nginx config must declare $hostname in server_name."
mapfile -t names <<< "$configured_names"
mapfile -t requested_domains <<< "$requested_names"
domain_list=$(nginx_unique_domains "${requested_domains[@]}" "${names[@]}")
mapfile -t domains <<< "$domain_list"
run_options+=("domains=${domains[*]}")

certificate_domains=()
for domain in "${domains[@]}"; do
  found=false
  for site_config in /etc/nginx/sites-enabled/*; do
    [[ -f $site_config ]] || continue
    site_names=$(nginx_site_names "$site_config")
    if grep -qxF -- "$domain" <<< "$site_names" &&
      grep -Eq '^[[:space:]]*listen[[:space:]]+(80|\[::\]:80|0\.0\.0\.0:80)([[:space:];])' "$site_config"; then
      found=true
      break
    fi
  done

  [[ $found == true ]] ||
    fail "Configure a direct nginx site for $domain first (site.sh $hostname --alias $domain for the same app)."
  certificate_domains+=(-d "$domain")
done

nginx -t
certbot --nginx --non-interactive --agree-tos --redirect --expand \
  --cert-name "$hostname" \
  "${certificate_domains[@]}" \
  -m "$email"
systemctl enable --now certbot.timer

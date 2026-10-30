#!/usr/bin/env bash
# Install nginx and certificate tooling on an Ubuntu server.
#
# Usage: sudo ./install-nginx.sh
# Requires root, Ubuntu, systemd, APT/network access, and the adjacent common.sh
# and lib/packages.sh files. Accepts no arguments and needs no interactive input.
# Installs nginx, certbot, and python3-certbot-nginx from configured repositories;
# validates nginx configuration, enables/starts nginx, and prints its version.
# Package defaults may create and serve the default site on port 80. Existing
# configuration is preserved by dpkg; invalid configuration stops this script.
# Does not create application sites, request certificates, open firewall ports,
# install PHP, or reload a running nginx after manual configuration edits.
# Reruns may upgrade these packages to repository candidates. Package scripts
# can restart services. Failures return nonzero without rolling back installs.
# Safe to invoke as a subprocess from a larger root-owned orchestration script.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-nginx.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-nginx server

refresh_packages
install_packages nginx certbot python3-certbot-nginx

/usr/sbin/nginx -t
systemctl enable --now nginx
/usr/sbin/nginx -v
echo 'nginx and certificate tooling installed. Use site.sh and https.sh to configure sites.'

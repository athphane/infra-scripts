#!/usr/bin/env bash
# Install Ubuntu's Supervisor package. Usage: sudo ./install-supervisor.sh
# Requires root, Ubuntu/systemd and APT access. Enables/starts the packaged
# daemon and verifies its control connection using an explicit config path.
# Preserves existing configuration; no Laravel workers are created. Reruns may
# upgrade the package; package-maintainer scripts may restart existing workers.
# Run laravel-worker.sh separately for each desired worker group.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-supervisor.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start install-supervisor server

refresh_packages
install_packages supervisor

systemctl enable --now supervisor
systemctl is-active --quiet supervisor || fail 'Supervisor did not start.'
supervisorctl -c /etc/supervisor/supervisord.conf pid

echo 'Supervisor is ready. Run laravel-worker.sh separately to configure queue workers.'

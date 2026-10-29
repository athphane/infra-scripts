#!/usr/bin/env bash
#
# Optional unattended-update configuration for provision.sh.
# Source after common.sh; no effect until setup_security_updates WORK_DIR runs.
# Requires root, unattended-upgrades, systemd, APT, and a prior config backup.
# Writes 99-infra-updates to enable daily indexes/upgrades and disable automatic
# reboots; validates effective APT settings and enables the APT timers.
# Existing allowed origins remain unchanged. Updates may restart services.
# Reruns replace this managed file; omission by the caller leaves prior policy.
# Failures return nonzero with completed changes retained. WORK_DIR holds the
# apt-config dump and is cleaned up by the caller. No shared mutable state.

setup_security_updates() {
  local work_dir=$1

  cat > /etc/apt/apt.conf.d/99-infra-updates <<'CONF'
// Managed by infra-scripts/provision.sh. Preserve the existing origin policy.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Automatic-Reboot "false";
CONF

  chmod 644 /etc/apt/apt.conf.d/99-infra-updates

  apt-config dump > "$work_dir/apt-config"
  grep -qxF 'APT::Periodic::Update-Package-Lists "1";' "$work_dir/apt-config"
  grep -qxF 'APT::Periodic::Unattended-Upgrade "1";' "$work_dir/apt-config"
  grep -qxF 'Unattended-Upgrade::Automatic-Reboot "false";' "$work_dir/apt-config"

  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer

  echo 'Automatic updates enabled using existing allowed origins; automatic reboot disabled.'
  echo 'Review origins: apt-config dump | grep -E "Allowed-Origins|Origins-Pattern"'
}

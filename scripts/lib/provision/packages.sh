#!/usr/bin/env bash
#
# Base operating-system package installation for provision.sh.
# Source after common.sh; no actions occur until install_provision_packages is called.
# Argument: true/false to include unattended-upgrades. Requires root and Ubuntu APT.
# Installs SSH, sudo, UFW, fail2ban/journal bindings and common administration tools.
# Updates indexes, waits for dpkg locks up to 300 seconds, retries downloads, and
# preserves existing configuration. Repository errors stop execution. No full OS
# upgrade, repository addition, or reboot. Package scripts may restart services.
# Reruns install repository candidates; completed package changes are not undone.
# All working variables are local; see the package list below for exact tools.

install_provision_packages() {
  local security_updates=$1
  local -a apt_options packages

  # Let apt handle dpkg locks atomically; never delete locks or kill their owners.
  apt_options=(
    -o DPkg::Lock::Timeout=300
    -o Acquire::Retries=3
    -o Dpkg::Options::=--force-confdef
    -o Dpkg::Options::=--force-confold
  )
  apt-get "${apt_options[@]}" -o APT::Update::Error-Mode=any update

  packages=(
    ca-certificates curl openssh-server sudo ufw fail2ban python3-systemd
    git unzip zip rsync jq htop vim-tiny bash-completion ncdu logrotate
  )
  if [[ $security_updates == true ]]; then
    packages+=(unattended-upgrades)
  fi

  DEBIAN_FRONTEND=noninteractive apt-get "${apt_options[@]}" install -y "${packages[@]}"
}

#!/usr/bin/env bash
# Shared APT helpers for install-*.sh; source after common.sh, do not execute.
# require_ubuntu checks root and Ubuntu. refresh_packages updates indexes and
# fails on repository errors. install_packages takes package names, checks all
# have candidates before installing, and preserves existing dpkg configuration.
# Installs wait up to 300 seconds for dpkg locks and retry downloads three times.
# Index-lock contention still fails; retry after the competing process finishes.
# Functions return nonzero on failure; sourcing this file makes no host changes.
# Does not add repositories, upgrade the whole OS, or reboot. Package-maintainer
# scripts may start/restart services. These helpers require common.sh's fail and
# require_root functions and its strict Bash settings.

require_ubuntu() {
  require_root

  local ID
  source /etc/os-release
  [[ $ID == ubuntu ]] || fail 'This installer targets Ubuntu.'
}

refresh_packages() {
  apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
}

install_packages() {
  local package candidate

  for package in "$@"; do
    if [[ $package == /*.deb && -f $package ]]; then
      continue
    fi
    candidate=$(LC_ALL=C apt-cache policy "$package" | awk '/Candidate:/ {print $2}')
    [[ -n $candidate && $candidate != '(none)' ]] ||
      fail "No APT candidate for $package. Configure a trusted repository providing it, then retry."
  done

  DEBIAN_FRONTEND=noninteractive apt-get \
    -o DPkg::Lock::Timeout=300 \
    -o Acquire::Retries=3 \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    install -y "$@"
}

#!/usr/bin/env bash
# Install Python 3.12 with virtual-environment support on Ubuntu.
#
# Usage: sudo ./install-python.sh
# Requires root, Ubuntu, APT/network access, common.sh, and lib/packages.sh.
# Accepts no arguments; installs python3.12 and python3.12-venv noninteractively.
# The minor series is fixed at 3.12; patch releases follow repository updates.
# Ubuntu 24.04 provides these packages; other releases must have a trusted
# repository supplying them. Missing candidates cause failure before installing
# either package. No third-party repository or source build is added automatically.
# Verifies /usr/bin/python3.12 reports 3.12 and can create a temporary venv with
# working pip, then removes that temporary environment on success or failure.
# Does not repoint /usr/bin/python3, install global pip packages, start services,
# create application environments, or change Ubuntu's system-Python selection.
# Create project environments as the application user, e.g.:
#   python3.12 -m venv .venv
#   .venv/bin/python -m pip install -r requirements.txt
# Reruns install available patch updates. Failures return nonzero; installed
# packages remain. No interactive prompts or automatic reboot.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-python.sh'
require_ubuntu

run_start install-python 3.12

refresh_packages
install_packages python3.12 python3.12-venv

[[ $(/usr/bin/python3.12 --version) == "Python 3.12."* ]] || fail "Expected Python 3.12."
venv_check=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$venv_check"
}

/usr/bin/python3.12 -m venv "$venv_check/venv"
"$venv_check/venv/bin/python" -m pip --version

/usr/bin/python3.12 --version
echo 'Python 3.12 and venv support installed. System python3 selection is unchanged.'

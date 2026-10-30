#!/usr/bin/env bash
# Install repository-packaged Node.js and npm on Ubuntu.
#
# Usage: sudo ./install-nodejs.sh
# Requires root, Ubuntu, APT/network access, common.sh, and lib/packages.sh.
# Accepts no arguments and performs noninteractive package installation.
# Installs nodejs and npm from configured repositories, then prints their
# versions using /usr/bin binaries. No NodeSource repository, nvm, or version
# manager is installed. The version follows the Ubuntu/repository candidate;
# this does not promise the newest upstream LTS. Existing repository conflicts
# (such as a vendor nodejs package bundling npm) must be reconciled separately.
# Does not install global npm tools, modify shell profiles, deploy applications,
# start services, run project installs, or replace user-managed Node versions.
# Other node binaries earlier on a user's PATH may still take precedence.
# Reruns may upgrade the packages. Existing dpkg configuration is preserved.
# Failures return nonzero and leave completed package changes in place.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-nodejs.sh'
require_ubuntu

run_start install-nodejs server

refresh_packages
install_packages nodejs npm

/usr/bin/node --version
/usr/bin/npm --version
echo 'Repository-packaged Node.js and npm installed.'

#!/usr/bin/env bash
# Configure an existing checkout using its owner's standard ~/.ssh/config.
# Usage: sudo ./github-deploy.sh CHECKOUT [ABSOLUTE_KEY_PATH]
# Detects the Linux owner and GitHub origin. Reuses ~/.ssh/github_deploy by
# default, generating it only if both key files are absent. Preserves other SSH
# entries, backs up a changed config beside it, converts origin to GitHub SSH,
# and removes a checkout-local core.sshCommand override. All key/SSH/Git work
# runs as the checkout owner. Prints only the public key; never pulls app code.
# One GitHub deploy key per Linux user; use dedicated site users. Does not add
# keys to GitHub, bypass host verification or change another user's SSH config.

source "$(dirname "$0")/common.sh"

[[ $# == 1 || $# == 2 ]] || fail 'Usage: github-deploy.sh CHECKOUT [ABSOLUTE_KEY_PATH]'
require_root
checkout=$(realpath -e -- "$1")
[[ -d $checkout ]] || fail 'Checkout must be a directory.'
owner=$(stat -c '%U' -- "$checkout")
validate_name "$owner"
home_directory=$(getent passwd "$owner" | cut -d: -f6)
[[ -n $home_directory && -d $home_directory ]] || fail 'Owner home directory is missing.'
key=${2:-$home_directory/.ssh/github_deploy}
[[ $key == /* ]] || fail 'Use an absolute key path.'

run_start github-deploy "$owner"
runuser -u "$owner" -- env -i \
  HOME="$home_directory" USER="$owner" LOGNAME="$owner" \
  PATH=/usr/local/bin:/usr/bin:/bin \
  bash -c 'cd "$HOME"; exec python3 - "$@"' bash checkout "$key" "$checkout" \
  < "$(dirname "$0")/lib/github-deploy.py"

echo 'Add the public key to that GitHub repository as a read-only deploy key if needed.'
printf 'Test as the owner: sudo -iu %s\n' "$owner"
printf 'Then: git -C %s ls-remote origin HEAD\n' "$checkout"

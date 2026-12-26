#!/usr/bin/env bash
# Configure an existing checkout using its owner's standard ~/.ssh/config.
# Usage: sudo ./github-deploy.sh CHECKOUT [ABSOLUTE_KEY_PATH]
# Detects the Linux owner and GitHub origin. Reuses ~/.ssh/github_deploy by
# default, generating it only if both key files are absent. Preserves other SSH
# entries, backs up a changed config beside it, converts origin to GitHub SSH,
# and removes a checkout-local core.sshCommand override. All key/SSH/Git work
# runs as the checkout owner. Prints the public key and GitHub settings URL, waits
# for an explicit "continue", then applies SSH/Git settings and verifies access
# using ls-remote. Requires a terminal; never pulls app code. Reruns reuse the key.
# One GitHub deploy key per Linux user; use dedicated site users. Does not add
# keys to GitHub, bypass host verification or change another user's SSH config.

source "$(dirname "$0")/common.sh"

[[ $# == 1 || $# == 2 ]] || fail 'Usage: github-deploy.sh CHECKOUT [ABSOLUTE_KEY_PATH]'
require_root
[[ -t 0 ]] || fail 'Run interactively: add the public key to GitHub before confirming.'
checkout=$(realpath -e -- "$1")
[[ -d $checkout ]] || fail 'Checkout must be a directory.'
owner=$(stat -c '%U' -- "$checkout")
validate_name "$owner"
home_directory=$(getent passwd "$owner" | cut -d: -f6)
[[ -n $home_directory && -d $home_directory ]] || fail 'Owner home directory is missing.'
key=${2:-$home_directory/.ssh/github_deploy}
[[ $key == /* ]] || fail 'Use an absolute key path.'

run_start github-deploy "$owner"
helper=$(infra_binary)

as_owner() {
  runuser -u "$owner" -- env -i \
    HOME="$home_directory" USER="$owner" LOGNAME="$owner" \
    PATH=/usr/local/bin:/usr/bin:/bin \
    bash -c 'cd "$HOME"; exec "$@"' bash "$@"
}

as_owner /dev/stdin _tool github prepare "$key" "$checkout" < "$helper"
echo 'Add this public key as a GitHub deploy key; leave Allow write access unchecked.'
read -r -p 'Type continue after adding the key (anything else stops): ' answer ||
  fail 'Input closed. Rerun the same command to reuse the key.'
[[ $answer == continue ]] || fail 'Stopped. Rerun the same command to reuse the key.'

as_owner /dev/stdin _tool github checkout "$key" "$checkout" < "$helper" > /dev/null
echo 'Verifying GitHub repository access...'
as_owner git -C "$checkout" ls-remote --exit-code origin HEAD
echo 'GitHub SSH deployment access is ready.'

#!/usr/bin/env bash
# Read-only script checks plus OpenSSH policy validation using temporary files.
# Requires Bash, sshd, and ssh-keygen. Does not provision the host or start sshd.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
script=$repo_dir/scripts/provision.sh
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

expect_rejection() {
  local expected=$1
  shift

  if bash "$script" "$@" > "$work_dir/output" 2>&1; then
    echo 'Expected input rejection.' >&2
    exit 1
  fi
  grep -qF "$expected" "$work_dir/output"
}

bash -n "$script"
expect_rejection 'Usage:'
expect_rejection 'Usage:' github
expect_rejection 'Usage:' github admin --unknown
expect_rejection 'Invalid GitHub username.' '../bad' admin
expect_rejection 'Use a lowercase name' github 'bad;command'
expect_rejection 'Choose a non-root' github root

# Exercise the actual generated policy with an installed OpenSSH parser.
awk '/^cat > "\$ssh_policy" / { copying=1; next }
     copying && /^CONF$/ { exit }
     copying { print }' "$script" > "$work_dir/policy"
[[ -s $work_dir/policy ]]
ssh-keygen -q -t ed25519 -N '' -f "$work_dir/host_key"
cat > "$work_dir/sshd_config" <<CONF
Include $work_dir/policy
HostKey $work_dir/host_key
PasswordAuthentication yes
PermitRootLogin yes
CONF

sshd_binary=$(command -v sshd || command -v sshd.pam)
"$sshd_binary" -t -f "$work_dir/sshd_config"
"$sshd_binary" -T -f "$work_dir/sshd_config" \
  -C user=admin,host=example.com,addr=192.0.2.10 > "$work_dir/effective"
for expected in 'permitrootlogin no' 'passwordauthentication no' \
  'kbdinteractiveauthentication no' 'authenticationmethods publickey' \
  'pubkeyauthentication yes' 'usepam yes' 'maxauthtries 3' \
  'x11forwarding no' 'allowagentforwarding no'; do
  grep -qxF "$expected" "$work_dir/effective"
done

echo 'Provision input and OpenSSH policy checks passed.'

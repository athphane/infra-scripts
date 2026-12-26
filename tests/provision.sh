#!/usr/bin/env bash
# Read-only script checks plus OpenSSH policy validation using temporary files.
# Requires Bash, sshd, and ssh-keygen. Does not provision the host or start sshd.
# Functions below are invoked by dynamically extracted script code.
# shellcheck disable=SC2329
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
expect_rejection 'Invalid GitHub username.' '../bad' admin --web --security-updates
expect_rejection 'Invalid GitHub username.' '../bad' admin --security-updates --web
expect_rejection 'Usage:' github admin --security-updates --invalid
expect_rejection 'Use a lowercase name' github 'bad;command'
expect_rejection 'Choose a non-root' github root

# Check RAM sizing boundaries using the function from the provision script.
# shellcheck source=scripts/lib/provision/swap.sh
source "$repo_dir/scripts/lib/provision/swap.sh"
[[ $(swap_target_mib 524288) == 1024 ]]
[[ $(swap_target_mib 1048576) == 2048 ]]
[[ $(swap_target_mib 1048577) == 2049 ]]
[[ $(swap_target_mib 2097152) == 4096 ]]
[[ $(swap_target_mib 8388608) == 4096 ]]

# Exercise the actual generated policy with an installed OpenSSH parser.
awk '
  /^[[:space:]]*cat > "\$ssh_policy" / {
    copying=1
    next
  }
  copying && /^CONF$/ {exit}
  copying {print}
' "$repo_dir/scripts/lib/provision/ssh.sh" > "$work_dir/policy"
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
  grep -iqxF "$expected" "$work_dir/effective"
done

# Exercise delayed service readiness without a live daemon or real sleeps.
# shellcheck source=scripts/lib/provision/firewall.sh
source "$repo_dir/scripts/lib/provision/firewall.sh"
(
  attempts=0
  fail2ban-client() {
    attempts=$((attempts + 1))
    [[ $attempts -ge 3 ]]
  }
  sleep() {
    :
  }
  fail() {
    echo "$*" >&2
    exit 1
  }
  wait_for_fail2ban "$work_dir"
  [[ $attempts == 3 ]]
)

if (
  fail2ban-client() {
    echo attempt >> "$work_dir/attempts"
    return 1
  }
  sleep() {
    :
  }
  fail() {
    exit 1
  }
  wait_for_fail2ban "$work_dir"
); then
  echo 'Expected failure when the jail never becomes ready.' >&2
  exit 1
fi
[[ $(wc -l < "$work_dir/attempts") == 10 ]]

echo 'Provision input, OpenSSH policy, and service readiness checks passed.'

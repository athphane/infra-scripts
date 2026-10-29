#!/usr/bin/env bash
#
# GitHub key import and administrator creation helpers for provision.sh.
# Source after common.sh. Sourcing performs no account or network operations.
# fetch_github_keys GITHUB_USER WORK_DIR downloads/validates public keys over HTTPS,
# prints fingerprints, writes github.keys/key in WORK_DIR, and sets shared key_count.
# setup_login_user LOGIN_USER HOME SUDO_FILE WORK_DIR BACKUP_DIR requires root,
# validated paths/account, packages, downloaded keys, and a configuration backup.
# Creates/reuses the user, adds sudo membership, sets home/.ssh permissions, merges
# keys without revocation, backs up authorized_keys, and prompts for a password if
# needed. Installs password-required sudo policy and refuses NOPASSWD conflicts.
# Reruns preserve existing keys/passwords. Errors call fail; completed account,
# password, and key changes remain. Caller owns temporary-file cleanup and backup.
# No SSH daemon or firewall changes occur here.

fetch_github_keys() {
  local github_user=$1
  local work_dir=$2
  local key

  curl --fail --silent --show-error --location --proto '=https' \
    --proto-redir '=https' --connect-timeout 15 --max-time 60 \
    --retry 3 --retry-max-time 180 \
    "https://github.com/$github_user.keys" > "$work_dir/github.keys"

  key_count=0
  while IFS= read -r key || [[ -n $key ]]; do
    [[ -n $key ]] || continue
    [[ $key == ssh-* || $key == ecdsa-* || $key == sk-* ]] || fail 'Unexpected GitHub key format.'
    printf '%s\n' "$key" > "$work_dir/key"
    ssh-keygen -lf "$work_dir/key" || fail 'GitHub returned an invalid SSH key.'
    key_count=$((key_count + 1))
  done < "$work_dir/github.keys"

  [[ $key_count -gt 0 ]] || fail 'GitHub published no SSH keys for this account.'
}

setup_login_user() {
  local login_user=$1
  local home_dir=$2
  local sudo_file=$3
  local work_dir=$4
  local backup_dir=$5
  local login_group authorized_keys key password_status sudo_policy

  if ! id "$login_user" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$login_user"
  fi
  usermod -aG sudo "$login_user"
  login_group=$(id -gn "$login_user")
  chmod 750 "$home_dir"
  install -d -m 700 -o "$login_user" -g "$login_group" "$home_dir/.ssh"

  authorized_keys=$home_dir/.ssh/authorized_keys
  if [[ -f $authorized_keys ]]; then
    cp -a "$authorized_keys" "$backup_dir/authorized_keys"
  fi
  touch "$authorized_keys"

  # An existing final key may not end in a newline; do not concatenate keys.
  if [[ -s $authorized_keys && $(tail -c 1 "$authorized_keys" | wc -l) == 0 ]]; then
    printf '\n' >> "$authorized_keys"
  fi
  while IFS= read -r key || [[ -n $key ]]; do
    [[ -n $key ]] || continue

    if ! grep -qxF -- "$key" "$authorized_keys"; then
      printf '%s\n' "$key" >> "$authorized_keys"
    fi
  done < "$work_dir/github.keys"

  chown "$login_user:$login_group" "$authorized_keys"
  chmod 600 "$authorized_keys"

  password_status=$(passwd -S "$login_user" | awk '{print $2}')
  if [[ $password_status != P ]]; then
    echo "Set the local sudo/console password for $login_user:"
    passwd "$login_user"
  fi

  cat > "$work_dir/sudoers" <<CONF
Defaults:$login_user timestamp_timeout=5,passwd_tries=3
$login_user ALL=(ALL:ALL) PASSWD: ALL
CONF

  visudo -cf "$work_dir/sudoers"
  install -m 440 "$work_dir/sudoers" "$sudo_file"
  visudo -c

  sudo_policy=$(LC_ALL=C sudo -l -U "$login_user")
  if [[ $sudo_policy == *NOPASSWD* ]]; then
    fail "Existing NOPASSWD policy for $login_user needs manual review. Backup: $backup_dir"
  fi
}

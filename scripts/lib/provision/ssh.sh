#!/usr/bin/env bash
#
# SSH port discovery, hardening, and recovery helpers for provision.sh.
# Source after common.sh; sourcing only defines functions. Requires root/OpenSSH,
# validated existing policy, verified second login, and the caller's backups.
# discover_ssh_ports validates SSH and socket listeners and fills shared ssh_ports;
# it also requires UFW IPv6 support. No listener ports are changed.
# harden_ssh BACKUP_DIR WORK_DIR SSH_POLICY writes the managed policy and leading
# Include, validates effective key-only/root-disabled settings, and reloads SSH.
# restore_ssh restores the prior main config/snippet (BACKUP_DIR SSH_POLICY).
# Both set shared
# ssh_restore_pending, which the caller's EXIT trap uses for interrupted writes.
# shellcheck disable=SC2034
# Reruns replace managed policy; validation/reload failure restores old config.
# No user, key, firewall, or unrelated configuration changes. Other completed
# provisioning operations are not rolled back. See policy below for all settings.

discover_ssh_ports() {
  local ssh_settings connection_port port
  local socket_listeners index address socket_type socket_port
  local -a listener_fields

  /usr/sbin/sshd -t
  ssh_settings=$(/usr/sbin/sshd -T)
  mapfile -t ssh_ports < <(awk '$1 == "port" {print $2}' <<< "$ssh_settings")
  if [[ -n ${SSH_CONNECTION:-} ]]; then
    read -r _ _ _ connection_port <<< "$SSH_CONNECTION"
    ssh_ports+=("$connection_port")
  fi

  [[ ${#ssh_ports[@]} -gt 0 ]] || fail 'Could not determine SSH ports.'
  for port in "${ssh_ports[@]}"; do
    [[ $port =~ ^[0-9]+$ && $port -ge 1 && $port -le 65535 ]] || fail 'Invalid SSH port.'
  done

  # Socket activation may listen on ports not reflected in sshd -T.
  if systemctl is-active --quiet ssh.socket; then
    socket_listeners=$(systemctl show ssh.socket --property=Listen --value)
    read -r -a listener_fields <<< "${socket_listeners//$'\n'/ }"
    (( ${#listener_fields[@]} > 0 && ${#listener_fields[@]} % 2 == 0 )) ||
      fail 'Could not parse SSH socket listeners.'
    for ((index = 0; index < ${#listener_fields[@]}; index += 2)); do
      address=${listener_fields[index]}
      socket_type=${listener_fields[index + 1]}
      [[ $socket_type == '(Stream)' ]] || fail 'Unrecognized SSH socket listener.'
      socket_port=${address##*:}
      [[ " ${ssh_ports[*]} " == *" $socket_port "* ]] ||
        fail "ssh.socket port $socket_port is absent from sshd settings. Reconcile listeners before continuing."
    done
  fi

  grep -Eq '^IPV6=yes$' /etc/default/ufw || fail 'Enable IPV6=yes in /etc/default/ufw before continuing.'
}

restore_ssh() {
  local backup_dir=$1
  local ssh_policy=$2

  cp -a "$backup_dir/etc/ssh/sshd_config" /etc/ssh/sshd_config
  if [[ -f $backup_dir/etc/ssh/infra-provision.conf ]]; then
    cp -a "$backup_dir/etc/ssh/infra-provision.conf" "$ssh_policy"
  else
    rm -f "$ssh_policy"
  fi

  ssh_restore_pending=false
}

harden_ssh() {
  local backup_dir=$1
  local work_dir=$2
  local ssh_policy=$3
  local ssh_settings setting

  ssh_restore_pending=true
  cat > "$ssh_policy" <<'CONF'
# Managed by infra-scripts/provision.sh.
PermitRootLogin no
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM yes
X11Forwarding no
AllowAgentForwarding no
MaxAuthTries 3
LoginGraceTime 30
MaxSessions 10
MaxStartups 10:30:60
CONF

  # First-obtained values win; place our include before cloud image defaults.
  {
    echo 'Include /etc/ssh/infra-provision.conf'
    sed '\|^Include /etc/ssh/infra-provision.conf$|d' /etc/ssh/sshd_config
  } > "$work_dir/sshd_config"
  install -m 600 "$work_dir/sshd_config" /etc/ssh/sshd_config

  if ! /usr/sbin/sshd -t; then
    restore_ssh "$backup_dir" "$ssh_policy"
    fail 'SSH validation failed; previous SSH configuration restored.'
  fi
  ssh_settings=$(/usr/sbin/sshd -T)

  for setting in 'permitrootlogin no' 'passwordauthentication no' \
    'kbdinteractiveauthentication no' 'pubkeyauthentication yes' \
    'authenticationmethods publickey' 'usepam yes'; do
    if ! grep -qxF "$setting" <<< "$ssh_settings"; then
      restore_ssh "$backup_dir" "$ssh_policy"
      fail "SSH policy conflict ($setting); previous configuration restored."
    fi
  done

  if ! systemctl reload ssh.service; then
    restore_ssh "$backup_dir" "$ssh_policy"
    systemctl reload ssh.service || true
    fail 'SSH reload failed; restored previous configuration.'
  fi

  ssh_restore_pending=false
}

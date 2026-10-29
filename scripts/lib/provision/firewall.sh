#!/usr/bin/env bash
#
# UFW and fail2ban helpers, sourced by provision.sh after common.sh.
# Sourcing performs no actions. Requires root, installed packages, backed-up
# configuration, and verified SSH access. setup_firewall WEB_FLAG SSH_PORT...
# allows SSH first, optionally TCP 80/443, denies incoming/routed traffic, allows
# outgoing traffic, enables low logging and UFW. Existing rules remain unchanged.
# setup_fail2ban WORK_DIR writes the sshd journal-backed jail: five failures in
# 10 minutes, one-hour UFW bans, loopback exemptions. Validates, enables/restarts
# the service, then calls wait_for_fail2ban WORK_DIR (up to ten seconds).
# Ban rules reject all traffic from banned addresses. Reruns replace the managed
# jail and repeat firewall/service operations. Errors stop without rollback;
# caller owns backups and WORK_DIR cleanup. No shared mutable state.

setup_firewall() {
  local allow_web=$1
  local port
  shift
  local -a ssh_ports=("$@")

  for port in "${ssh_ports[@]}"; do
    ufw allow "$port/tcp" comment 'SSH administration'
  done

  if [[ $allow_web == true ]]; then
    ufw allow 80/tcp comment 'HTTP'
    ufw allow 443/tcp comment 'HTTPS'
  fi

  ufw default deny incoming
  ufw default deny routed
  ufw default allow outgoing
  ufw logging low
  ufw --force enable
}

setup_fail2ban() {
  local work_dir=$1

  cat > /etc/fail2ban/jail.d/99-infra.local <<'CONF'
[sshd]
enabled = true
backend = systemd
filter = sshd
banaction = ufw
maxretry = 5
findtime = 10m
bantime = 1h
ignoreip = 127.0.0.1/8 ::1
CONF

  fail2ban-client -t
  systemctl enable fail2ban
  systemctl restart fail2ban
  wait_for_fail2ban "$work_dir"
}

wait_for_fail2ban() {
  local work_dir=$1
  local fail2ban_ready
  local attempt

  # Type=simple services can return before their control socket/jail is ready.
  fail2ban_ready=false
  for ((attempt = 1; attempt <= 10; attempt++)); do
    if fail2ban-client status sshd > "$work_dir/fail2ban-status" 2>&1; then
      fail2ban_ready=true
      break
    fi
    sleep 1
  done

  cat "$work_dir/fail2ban-status"
  [[ $fail2ban_ready == true ]] ||
    fail 'fail2ban sshd jail did not become ready; inspect journalctl -u fail2ban.'
}

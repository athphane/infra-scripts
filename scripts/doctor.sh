#!/usr/bin/env bash
# Health report (writes run history only) for servers managed by these scripts.
# Usage: sudo ./doctor.sh [--docker-user USER]
# Requires root, Ubuntu/systemd, common.sh, lib/packages.sh, lib/doctor.sh, and
# lib/provision/swap.sh. Runs local checks only; never installs, repairs, reloads,
# changes firewall rules, refreshes APT, pulls images, or writes configuration.
# Checks SSH authentication policy, UFW/IPv6, fail2ban jail, swap size and the
# managed swap's active/fstab state, root disk usage, pending reboot, failed units,
# nginx/FPM configuration and service status, installed database services and
# non-loopback listeners on standard DB ports. Optional software is SKIP when
# absent. PostgreSQL clusters are checked individually rather than relying on
# the aggregate service. PHP CLI/FPM extensions are checked against the shared
# install-php.sh baseline; missing extensions are warnings, pcntl is CLI-only.
# --docker-user verifies that user's daemon is rootless and system Docker units
# are masked; without it, rootful activity is reported but user daemons are SKIP.
# Checks can fail because of permissions, authentication, missing tools, or a
# 15-second command timeout; inspect service logs manually. No secrets/logs or
# environment contents are printed. Commands may generate ordinary audit logs.
# Exit 0: no findings; 1: failures; 2: warnings only. All checks continue after a
# finding. Invalid invocation also fails. Disk usage >=90%, insufficient swap,
# pending reboot, and unexpected DB listeners are warnings. This is not an
# external firewall scan, full security audit, backup check, or app health test.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"
source "$(dirname "$0")/lib/doctor.sh"
source "$(dirname "$0")/lib/php.sh"
source "$(dirname "$0")/lib/provision/swap.sh"

[[ $# == 0 || ( $# == 2 && $1 == --docker-user ) ]] || fail 'Usage: doctor.sh [--docker-user USER]'
docker_user=${2:-}

if [[ -n $docker_user ]]; then
  validate_name "$docker_user"
  [[ $docker_user != root ]] || fail 'Docker user must be non-root.'
  id "$docker_user" >/dev/null 2>&1 || fail 'Docker user does not exist.'
fi

require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

run_start doctor server "docker_user=$docker_user"

doctor_failures=0
doctor_warnings=0

doctor_check 'SSH configuration syntax' /usr/sbin/sshd -t
if ssh_settings=$(timeout 15 /usr/sbin/sshd -T 2>/dev/null); then
  for setting in \
    'permitrootlogin no' \
    'passwordauthentication no' \
    'kbdinteractiveauthentication no' \
    'authenticationmethods publickey'; do
    if grep -qxF "$setting" <<< "$ssh_settings"; then
      doctor_report PASS "SSH: $setting"
    else
      doctor_report FAIL "SSH: expected $setting (global defaults; Match rules need separate review)"
    fi
  done
else
  doctor_report FAIL 'Unable to read effective SSH configuration'
fi

if ufw_status=$(LC_ALL=C timeout 15 ufw status 2>/dev/null) && [[ $ufw_status == *'Status: active'* ]]; then
  doctor_report PASS 'UFW active (rules and external reachability still need review)'
else
  doctor_report FAIL 'UFW inactive or unavailable'
fi

doctor_check 'UFW IPv6 enabled' grep -Eq '^IPV6=yes$' /etc/default/ufw
doctor_check 'fail2ban SSH jail responding' fail2ban-client status sshd

ram_kib=$(awk '$1 == "MemTotal:" {print $2}' /proc/meminfo)
swap_kib=$(awk '$1 == "SwapTotal:" {print $2}' /proc/meminfo)
if [[ $ram_kib =~ ^[0-9]+$ && $swap_kib =~ ^[0-9]+$ ]]; then
  target_mib=$(swap_target_mib "$ram_kib")
  if (( swap_kib >= target_mib * 1024 - 1024 )); then
    doctor_report PASS "Swap meets ${target_mib} MiB target (1 MiB header tolerance)"
  else
    doctor_report WARN "Swap below target: $((swap_kib / 1024)) MiB active; $target_mib MiB wanted"
  fi
else
  doctor_report FAIL 'Cannot read RAM/swap totals'
fi

if [[ -e /swapfile.infra ]]; then
  # The awk field references are interpreted by awk, not Bash.
  # shellcheck disable=SC2016
  doctor_check 'Managed swap has a persistent fstab entry' awk \
    '$1 == "/swapfile.infra" && $3 == "swap" && $4 !~ /noauto/ {found=1} END {exit !found}' /etc/fstab
  if active_swap=$(swapon --show --noheadings --raw --output NAME) && grep -qxF /swapfile.infra <<< "$active_swap"; then
    doctor_report PASS 'Managed swap active'
  else
    doctor_report FAIL 'Managed swap file exists but is inactive'
  fi
else
  doctor_report SKIP 'No managed swap file; other swap persistence not verified'
fi

usage_percent=$(df -P / | awk '
  NR == 2 {
    gsub(/%/, "", $5)
    print $5
  }
')
if [[ $usage_percent =~ ^[0-9]+$ ]]; then
  if (( usage_percent >= 90 )); then
    doctor_report WARN "Root filesystem ${usage_percent}% full"
  else
    doctor_report PASS "Root filesystem ${usage_percent}% full"
  fi
else
  doctor_report FAIL 'Cannot read root filesystem usage'
fi

if [[ -e /var/run/reboot-required ]]; then
  doctor_report WARN 'Reboot required'
else
  doctor_report PASS 'No reboot-required marker'
fi

if failed_units=$(systemctl --failed --no-legend --plain --no-pager 2>/dev/null); then
  if [[ -n $failed_units ]]; then
    doctor_report FAIL 'Failed systemd units exist; inspect systemctl --failed'
  else
    doctor_report PASS 'No failed systemd units'
  fi
else
  doctor_report FAIL 'Unable to query failed systemd units'
fi

for service in nginx mysql redis-server valkey-server; do
  if ! load_state=$(systemctl show "$service.service" -p LoadState --value 2>/dev/null); then
    doctor_report FAIL "Unable to query $service service"
    continue
  fi

  if [[ $load_state == loaded ]]; then
    doctor_check "$service service active" systemctl is-active --quiet "$service"

    # The Redis command substitution runs inside the bounded child shell.
    # shellcheck disable=SC2016
    case $service in
      nginx)
        doctor_check 'nginx configuration valid' /usr/sbin/nginx -t
        ;;
      mysql)
        doctor_check 'MySQL socket responds' mysqladmin --no-defaults --protocol=socket --user=root ping
        ;;
      redis-server)
        doctor_check 'Redis responds with PONG' bash -c '[[ $(redis-cli -h 127.0.0.1 --raw PING) == PONG ]]'
        ;;
      valkey-server)
        doctor_check 'Valkey responds with PONG' bash -c '[[ $(valkey-cli -h 127.0.0.1 --raw PING) == PONG ]]'
        ;;
    esac
  else
    doctor_report SKIP "$service not installed"
  fi
done

if command -v pg_lsclusters >/dev/null; then
  if clusters=$(pg_lsclusters --no-header); then
    while read -r version cluster port _; do
      [[ -n $version ]] || continue
      doctor_check "PostgreSQL $version/$cluster active" \
        systemctl is-active --quiet "postgresql@$version-$cluster.service"
      doctor_check "PostgreSQL $version/$cluster accepting connections" pg_isready -h 127.0.0.1 -p "$port"
    done <<< "$clusters"
    [[ -n $clusters ]] || doctor_report WARN 'PostgreSQL tools installed but no clusters found'
  else
    doctor_report FAIL 'Cannot list PostgreSQL clusters'
  fi
else
  doctor_report SKIP 'PostgreSQL not installed'
fi

shopt -s nullglob
if php_ppa_configured; then
  doctor_report WARN "Deprecated PHP PPA enabled. Run sudo ./scripts/setup-php-repository.sh"
fi

fpm_binaries=(/usr/sbin/php-fpm[0-9]*)
mapfile -t extensions < <(php_deployment_extensions)
for binary in "${fpm_binaries[@]}"; do
  version=${binary##*php-fpm}
  doctor_check "PHP $version FPM configuration" "$binary" -t
  doctor_check "PHP $version FPM service" systemctl is-active --quiet "php$version-fpm"

  for sapi in CLI FPM; do
    module_binary=/usr/bin/php$version
    [[ $sapi != FPM ]] || module_binary=$binary
    if modules=$(timeout 15 "$module_binary" -m 2>/dev/null | normalize_php_modules); then
      missing=()
      for extension in "${extensions[@]}"; do
        [[ $sapi == FPM && $extension == pcntl ]] && continue
        if ! grep -qxF "$extension" <<< "$modules"; then
          missing+=("$extension")
        fi
      done

      if (( ${#missing[@]} > 0 )); then
        doctor_report WARN "PHP $version $sapi missing modules: ${missing[*]}"
      else
        doctor_report PASS "PHP $version $sapi deployment extensions loaded"
      fi
    else
      doctor_report FAIL "PHP $version $sapi module check failed"
    fi
  done
done

(( ${#fpm_binaries[@]} > 0 )) || doctor_report SKIP 'No PHP-FPM versions found'

if listeners=$(ss -H -lnt 2>/dev/null); then
  exposed=$(awk '$4 ~ /:(3306|33060|5432|6379)$/ && $4 !~ /^(127\.|\[::1\]:|::1:)/ {print $4}' <<< "$listeners")
  if [[ -n $exposed ]]; then
    doctor_report WARN "Standard database ports have non-loopback listeners: ${exposed//$'\n'/, }"
  else
    doctor_report PASS 'No non-loopback listeners on standard database ports (custom ports not checked)'
  fi
else
  doctor_report FAIL 'Unable to inspect TCP listeners'
fi

if systemctl is-active --quiet docker.service || systemctl is-active --quiet docker.socket; then
  doctor_report WARN 'Rootful Docker active; published ports may bypass UFW'
fi

if [[ -n $docker_user ]]; then
  docker_uid=$(id -u "$docker_user")
  if security_options=$(timeout 15 runuser -u "$docker_user" -- env -u DOCKER_CONTEXT -u DOCKER_HOST \
    XDG_RUNTIME_DIR="/run/user/$docker_uid" \
    docker --host "unix:///run/user/$docker_uid/docker.sock" info --format '{{json .SecurityOptions}}' 2>/dev/null) &&
    grep -q '"name=rootless"' <<< "$security_options"; then
    doctor_report PASS "Docker daemon for $docker_user is rootless"
  else
    doctor_report FAIL "Cannot verify rootless Docker for $docker_user"
  fi

  for unit in docker.service docker.socket; do
    if [[ $(systemctl is-enabled "$unit" 2>/dev/null || true) == masked ]]; then
      doctor_report PASS "System $unit masked"
    else
      doctor_report FAIL "System $unit not masked"
    fi
  done
else
  doctor_report SKIP 'Rootless Docker checks require --docker-user USER'
fi

printf '\nResults: %s failure(s), %s warning(s).\n' "$doctor_failures" "$doctor_warnings"

(( doctor_failures == 0 )) || exit 1
(( doctor_warnings == 0 )) || exit 2

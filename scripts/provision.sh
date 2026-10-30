#!/usr/bin/env bash
#
# Provision a fresh Ubuntu server with a key-only SSH administrator and firewall.
#
# Usage:
#   sudo ./provision.sh GITHUB_USER LOGIN_USER [--web] [--security-updates]
#   ./provision.sh GITHUB_USER LOGIN_USER [--web] [--security-updates]   # Already running as root.
#
# Requirements:
#   Ubuntu with systemd, Bash, common.sh beside this file, internet/package
#   repository access, and a terminal. Run as root or through sudo. Both names
#   are required. --web additionally allows inbound TCP 80/443; the default
#   allows SSH only. Keep the initial session and provider console available.
#   Intended for a fresh machine, not a migration of an existing SSH policy.
#   Uses the existing SSH ports; does not change ssh.socket or SSH listeners.
#
# Actions:
#   Install ca-certificates, curl, openssh-server, sudo, ufw, fail2ban,
#   python3-systemd, git, unzip, zip, rsync, jq, htop, vim-tiny, and bash-completion.
#   Also install ncdu and logrotate. Package installs wait up to five minutes
#   for dpkg locks, retry downloads three times, and keep existing configuration
#   when dpkg cannot choose a default. apt update fails on repository errors;
#   its list lock is not covered by the dpkg timeout, so retry after contention.
#   No full system upgrade or reboot. Generate missing SSH host keys only.
#   --security-updates installs unattended-upgrades, enables daily update timers,
#   and disables automatic reboot in /etc/apt/apt.conf.d/99-infra-updates.
#   Preserve existing allowed origins (Ubuntu security defaults on fresh images;
#   custom origins remain eligible). Report reboot-required state at completion.
#   Omitting the option preserves existing automatic-update policy, including
#   policy from an earlier run. Updates can restart services even without reboot.
#   Fetch https://github.com/GITHUB_USER.keys once over HTTPS. Validate every
#   nonempty key with ssh-keygen before changing accounts or authentication.
#   GitHub must publish at least one valid key; no periodic synchronization.
#
#   Set up total swap of min(2 x MemTotal, 4096 MiB), rounded up to MiB.
#   Preserve/count other active swap; add the shortfall in /swapfile.infra,
#   mode 600, and persist it in /etc/fstab after successful activation. Existing
#   swap above the cap is preserved, not forcibly disabled. File sizes include
#   a small swap header, so usable swap is slightly less than allocated space.
#   New files require ext4/XFS and enough disk to leave 1 GiB free. Refuse
#   inactive fstab swap, mismatched managed files, and symlinks for review.
#   Reruns reuse matching managed swap; RAM changes requiring resize are manual.
#   fstab is backed up; active swap is not rolled back after later failures.
#   Kernel swappiness and other VM tuning remain at their existing settings.
#
#   Create LOGIN_USER with /bin/bash and /home/LOGIN_USER if absent, or reuse
#   a local, non-system account with that exact home and shell. Add it to sudo,
#   set its home to 750 and .ssh to 700, and append missing GitHub keys to
#   authorized_keys (600), preserving existing keys. Display fingerprints.
#   Prompt through passwd for a local password if the account lacks one; it
#   is used for sudo/console login, never stored by this script. Configure sudo
#   to require this user's password, with a five-minute cache and three tries.
#   Refuse to continue if another sudo policy still grants NOPASSWD access.
#
#   Pause until the operator confirms a second, key-only SSH login and sudo
#   work. Then prepend a managed Include to sshd_config, disable root SSH,
#   passwords, keyboard-interactive and empty-password authentication; require
#   public keys; retain PAM account/session checks; disable X11 and agent
#   forwarding; set MaxAuthTries=3, LoginGraceTime=30, MaxSessions=10, and
#   MaxStartups=10:30:60. TCP forwarding remains available for administration.
#   Other existing accounts with keys retain SSH access. Local root/password
#   console login is not disabled. No PAM lockout policy or password expiry is
#   imposed. Set a login-shell umask of 027 in /etc/profile.d/infra-login.sh.
#
#   Validate SSH syntax and effective authentication settings before reload.
#   Allow all sshd-configured TCP ports and any SSH_CONNECTION server port in
#   UFW before enabling it. Custom socket listeners require
#   manual reconciliation; the script checks active ssh.socket listener ports
#   against this allow list. Require UFW IPv6 support, deny incoming/routed
#   traffic, allow outgoing, enable low logging, and optionally allow 80/443.
#   Existing UFW rules are preserved; inspect them, as they may allow more.
#
#   Configure fail2ban's sshd jail using the systemd journal (not auth.log),
#   five failures in ten minutes, a one-hour ban, and loopback exemptions.
#   Its UFW action rejects all traffic from banned addresses, not only SSH.
#   Validate configuration, enable/restart fail2ban, and show jail/firewall
#   status, waiting up to ten seconds for the jail to become ready. SSH is
#   reloaded, not restarted; the socket configuration is intact.
#
# Files and failure recovery:
#   Managed files: /etc/ssh/infra-provision.conf, a leading Include in
#   /etc/ssh/sshd_config, /etc/sudoers.d/99-infra-LOGIN_USER,
#   /etc/profile.d/infra-login.sh, /etc/fail2ban/jail.d/99-infra.local,
#   /swapfile.infra, and its /etc/fstab entry.
#   Before configuration edits, save /etc/ssh, /etc/ufw, /etc/default/ufw,
#   /etc/sudoers.d, /etc/fail2ban, /etc/profile.d, and /etc/apt/apt.conf.d under a
#   root-only /root/provision-backup.TIMESTAMP.XXXXXX directory.
#   Existing authorized_keys
#   is also copied there. Packages, accounts, passwords, and group membership
#   are not rolled back. Failed SSH validation/reload restores the prior main
#   SSH config and managed snippet. Later failures can leave hardening applied;
#   use the retained session/console and backup to recover. UFW is not reset.
#
# Reruns:
#   Re-fetch and merge keys (never revoke removed GitHub keys), repeat package
#   operations, replace managed settings, and require login verification again.
#   Refuse symlinked managed files or custom Match/Allow/Deny SSH policies that
#   need review. No concurrent runs (flock). This does not configure provider
#   firewalls, DNS, apps, databases, backups, or Docker networking. Docker can
#   bypass UFW; exposed container ports require their own policy.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/provision/swap.sh"
source "$(dirname "$0")/lib/provision/packages.sh"
source "$(dirname "$0")/lib/provision/user.sh"
source "$(dirname "$0")/lib/provision/ssh.sh"
source "$(dirname "$0")/lib/provision/firewall.sh"
source "$(dirname "$0")/lib/provision/updates.sh"

usage='Usage: provision.sh GITHUB_USER LOGIN_USER [--web] [--security-updates]'
[[ $# -ge 2 ]] || fail "$usage"
github_user=$1
login_user=$2
shift 2

allow_web=false
security_updates=false
for option in "$@"; do
  case $option in
    --web)
      allow_web=true
      ;;
    --security-updates)
      security_updates=true
      ;;
    *)
      fail "$usage"
      ;;
  esac
done

[[ $github_user =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || fail 'Invalid GitHub username.'
validate_name "$login_user"
[[ $login_user != root ]] || fail 'Choose a non-root login user.'
require_root
[[ -t 0 && -t 1 ]] || fail 'Run interactively in a terminal.'
source /etc/os-release
[[ $ID == ubuntu ]] || fail 'This script targets Ubuntu.'
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

exec 9>/run/infra-provision.lock
flock -n 9 || fail 'Another provision run is active.'
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

run_start provision server "github_user=$github_user" "login_user=$login_user" \
  "web=$allow_web" "security_updates=$security_updates"

# This baseline cannot safely reconcile arbitrary per-user authentication rules.
if grep -Eiq '^[[:space:]]*(Match|AllowUsers|AllowGroups|DenyUsers|DenyGroups)[[:space:]]' \
  /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null; then
  fail 'Existing SSH Match/Allow/Deny policy needs manual review first.'
fi

home_dir=/home/$login_user
sudo_file=/etc/sudoers.d/99-infra-$login_user
ssh_policy=/etc/ssh/infra-provision.conf
for path in /etc/ssh/sshd_config "$ssh_policy" "$sudo_file" \
  /etc/profile.d/infra-login.sh /etc/fail2ban/jail.d/99-infra.local \
  /etc/apt/apt.conf.d/99-infra-updates \
  "$home_dir" "$home_dir/.ssh" "$home_dir/.ssh/authorized_keys"; do
  [[ ! -L $path ]] || fail "Refusing symlink: $path"
done

if getent passwd "$login_user" >/dev/null; then
  account=$(getent passwd "$login_user")
  IFS=: read -r _ _ account_uid _ _ account_home account_shell <<< "$account"
  [[ $account_uid -ge 1000 && $account_uid -lt 65534 &&
     $account_home == "$home_dir" && $account_shell == /bin/bash ]] ||
    fail 'Existing user must be a normal account with /home/USER and /bin/bash.'
  grep -q "^$login_user:" /etc/passwd || fail 'Only local accounts are supported.'
fi

install_provision_packages "$security_updates"

work_dir=$(mktemp -d)
ssh_restore_pending=false

run_cleanup() {
  if [[ $ssh_restore_pending == true ]]; then
    restore_ssh "$backup_dir" "$ssh_policy"
    echo 'Restored previous SSH configuration after an incomplete update.' >&2
  fi

  rm -rf "$work_dir"
}

fetch_github_keys "$github_user" "$work_dir"

backup_dir=$(mktemp -d "/root/provision-backup.$(date +%Y%m%d-%H%M%S).XXXXXX")
for path in \
  /etc/ssh /etc/ufw /etc/default/ufw \
  /etc/sudoers.d /etc/fail2ban /etc/profile.d \
  /etc/apt/apt.conf.d /etc/fstab; do
  cp -a --parents "$path" "$backup_dir"
done
echo "Configuration backup: $backup_dir"

# Creates only missing host keys; existing server identities are preserved.
ssh-keygen -A

setup_swap

setup_login_user "$login_user" "$home_dir" "$sudo_file" "$work_dir" "$backup_dir"

cat <<MESSAGE
Keys installed for $login_user. KEEP THIS SESSION OPEN.
In a SECOND terminal, connect using a GitHub private key:
  ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no $login_user@SERVER
Use your existing SSH port (-p PORT) if it is not 22.
In that session, run:
  sudo -k
  sudo -v
Only continue after both key login and password-based sudo succeed.
MESSAGE
read -r -p 'Type VERIFIED to apply SSH hardening and enable the firewall: ' confirmation
[[ $confirmation == VERIFIED ]] ||
  fail 'Stopped before SSH/firewall changes; user and keys remain installed.'

discover_ssh_ports

harden_ssh "$backup_dir" "$work_dir" "$ssh_policy"

printf '%s\n' '# Managed by infra-scripts/provision.sh.' 'umask 027' > /etc/profile.d/infra-login.sh
chmod 644 /etc/profile.d/infra-login.sh

setup_firewall "$allow_web" "${ssh_ports[@]}"

setup_fail2ban "$work_dir"

if [[ $security_updates == true ]]; then
  setup_security_updates "$work_dir"
fi

ufw status verbose

echo "Provisioned $login_user with $key_count GitHub keys. Backup: $backup_dir"
echo 'Verify another new SSH session now before closing your retained sessions.'

if [[ -f /var/run/reboot-required ]]; then
  echo 'A reboot is required. Schedule it after verifying SSH access; no reboot was performed.'
fi

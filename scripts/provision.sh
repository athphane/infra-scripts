#!/usr/bin/env bash
#
# Provision a fresh Ubuntu server with a key-only SSH administrator and firewall.
#
# Usage:
#   sudo ./provision.sh GITHUB_USER LOGIN_USER [--web]
#   ./provision.sh GITHUB_USER LOGIN_USER [--web]   # Already running as root.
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
#   No full system upgrade, automatic reboot, or unattended-upgrade policy.
#   Fetch https://github.com/GITHUB_USER.keys once over HTTPS. Validate every
#   nonempty key with ssh-keygen before changing accounts or authentication.
#   GitHub must publish at least one valid key; no periodic synchronization.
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
#   status. SSH is reloaded, not restarted; the socket configuration is intact.
#
# Files and failure recovery:
#   Managed files: /etc/ssh/infra-provision.conf, a leading Include in
#   /etc/ssh/sshd_config, /etc/sudoers.d/99-infra-LOGIN_USER,
#   /etc/profile.d/infra-login.sh, /etc/fail2ban/jail.d/99-infra.local.
#   Before configuration edits, save /etc/ssh, /etc/ufw, /etc/default/ufw,
#   /etc/sudoers.d, /etc/fail2ban, and /etc/profile.d under a root-only
#   /root/provision-backup.TIMESTAMP.XXXXXX directory. Existing authorized_keys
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

usage='Usage: provision.sh GITHUB_USER LOGIN_USER [--web]'
[[ $# == 2 || ( $# == 3 && $3 == --web ) ]] || fail "$usage"
github_user=$1
login_user=$2
allow_web=${3:-}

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

apt-get update
apt-get install -y \
  ca-certificates curl openssh-server sudo ufw fail2ban python3-systemd \
  git unzip zip rsync jq htop vim-tiny bash-completion

work_dir=$(mktemp -d)
ssh_restore_pending=false
cleanup() {
  local exit_status=$?

  if [[ $ssh_restore_pending == true ]]; then
    restore_ssh
    echo 'Restored previous SSH configuration after an incomplete update.' >&2
  fi
  rm -rf "$work_dir"
  return "$exit_status"
}
trap cleanup EXIT
curl --fail --silent --show-error --location --proto '=https' \
  --proto-redir '=https' --connect-timeout 15 --max-time 60 \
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

backup_dir=$(mktemp -d "/root/provision-backup.$(date +%Y%m%d-%H%M%S).XXXXXX")
for path in /etc/ssh /etc/ufw /etc/default/ufw /etc/sudoers.d /etc/fail2ban /etc/profile.d; do
  cp -a --parents "$path" "$backup_dir"
done
echo "Configuration backup: $backup_dir"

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

cat <<MESSAGE
Keys installed for $login_user. KEEP THIS SESSION OPEN.
In a SECOND terminal, connect using a GitHub private key:
  ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no $login_user@SERVER
Use your existing SSH port (-p PORT) if it is not 22.
In that session, run: sudo -k; sudo -v
Only continue after both key login and password-based sudo succeed.
MESSAGE
read -r -p 'Type VERIFIED to apply SSH hardening and enable the firewall: ' confirmation
[[ $confirmation == VERIFIED ]] || fail 'Stopped before SSH/firewall changes; user and keys remain installed.'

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

restore_ssh() {
  cp -a "$backup_dir/etc/ssh/sshd_config" /etc/ssh/sshd_config
  if [[ -f $backup_dir/etc/ssh/infra-provision.conf ]]; then
    cp -a "$backup_dir/etc/ssh/infra-provision.conf" "$ssh_policy"
  else
    rm -f "$ssh_policy"
  fi
  ssh_restore_pending=false
}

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
  restore_ssh
  fail 'SSH validation failed; previous SSH configuration restored.'
fi
ssh_settings=$(/usr/sbin/sshd -T)
for setting in 'permitrootlogin no' 'passwordauthentication no' \
  'kbdinteractiveauthentication no' 'pubkeyauthentication yes' \
  'authenticationmethods publickey' 'usepam yes'; do
  if ! grep -qxF "$setting" <<< "$ssh_settings"; then
    restore_ssh
    fail "SSH policy conflict ($setting); previous configuration restored."
  fi
done
if ! systemctl reload ssh.service; then
  restore_ssh
  systemctl reload ssh.service || true
  fail 'SSH reload failed; restored previous configuration.'
fi

ssh_restore_pending=false

printf '%s\n' '# Managed by infra-scripts/provision.sh.' 'umask 027' > /etc/profile.d/infra-login.sh
chmod 644 /etc/profile.d/infra-login.sh

for port in "${ssh_ports[@]}"; do
  ufw allow "$port/tcp" comment 'SSH administration'
done
if [[ $allow_web == --web ]]; then
  ufw allow 80/tcp comment 'HTTP'
  ufw allow 443/tcp comment 'HTTPS'
fi
ufw default deny incoming
ufw default deny routed
ufw default allow outgoing
ufw logging low
ufw --force enable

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
fail2ban-client status sshd
ufw status verbose

echo "Provisioned $login_user with $key_count GitHub keys. Backup: $backup_dir"
echo 'Verify another new SSH session now before closing your retained sessions.'

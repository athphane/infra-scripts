# Set up a new Ubuntu server

This guide takes a fresh Ubuntu 24.04 amd64 VPS through provisioning and installing
nginx, PHP 8.4 and MySQL 8.4. Run commands one at a time. Examples assume a full
repository checkout at `~/infra-scripts`, with commands under `scripts/`.
If you copy only the contents of `scripts/`, omit `scripts/` in the commands.

To run these steps remotely with the workstation CLI, see
[Provision a fresh Ubuntu VPS](workstation.md#provision-a-fresh-ubuntu-vps).
It also installs the dashboard and registers the administrator.

## 1. Prepare access

Create the VPS yourself and keep its provider console available. Add your public
SSH key to your GitHub account; provisioning downloads those public keys to
create your normal administrator. Keep your initial SSH session open throughout.
Allow your SSH port in the provider firewall and, for direct websites, TCP 80/443.
Provider firewalls and DNS are configured manually.

You can copy the scripts from your computer without giving the server Git access:

```sh
scp -r ./scripts root@SERVER_IP:/root/infra-scripts
ssh root@SERVER_IP
cd /root/infra-scripts
```

This copy contains the script files directly, so provisioning below is
`./provision.sh`. Keep `common.sh` and the entire `lib/` directory together.
Alternatively, clone the private repository using the next section.

## 2. Optional: clone the private repository

Generate a repository-specific key as the account that will clone/pull:

```sh
mkdir -p ~/.ssh
chmod 700 ~/.ssh
ssh-keygen -t ed25519 -f ~/.ssh/infra_scripts -C 'infra-scripts server'
cat ~/.ssh/infra_scripts.pub
```

Replace `example-org/infra-scripts` below with your repository. Add the public key
to that repository's Settings → Deploy keys, with
write access unchecked. Keep the private key on the server. Preserve existing SSH
configuration and add this entry once:

```sshconfig
Host github-infra
    HostName github.com
    User git
    IdentityFile ~/.ssh/infra_scripts
    IdentitiesOnly yes
```

```sh
chmod 600 ~/.ssh/config
git clone git@github-infra:example-org/infra-scripts.git ~/infra-scripts
cd ~/infra-scripts
```

Verify GitHub's host fingerprint on first connection. In a full checkout,
use `./scripts/provision.sh` below. Cloning installs nothing. GitHub access for
root is not automatically available to the administrator you create later.

## 3. Provision the administrator and host

For the scripts-only copy while logged in as root:

```sh
./provision.sh YOUR_GITHUB_USERNAME admin --web --security-updates
```

For a full checkout from an existing sudo account:

```sh
sudo ./scripts/provision.sh YOUR_GITHUB_USERNAME admin --web --security-updates
```

Both usernames are required. Omit `--web` for SSH-only inbound access. Omit
`--security-updates` to leave automatic-update policy alone. Provisioning installs
administration tools, imports keys, creates/reuses `admin`, and prompts for a local
password for sudo if necessary. Enter that password in `passwd`, not in a command.

Swap targets twice RAM, capped at 4 GiB. Existing active swap counts; a shortfall
goes in `/swapfile.infra`, persisted in `/etc/fstab`. Existing larger swap remains.
Automatic creation requires ext4/XFS and leaves at least 1 GiB free. Conflicting
or incorrectly sized managed swap requires manual review, not automatic resizing.

## 4. Verify the second login before confirming

When provisioning pauses, open another terminal on your computer:

```sh
ssh -o PreferredAuthentications=publickey \
  -o PasswordAuthentication=no admin@SERVER_IP
sudo -k
sudo -v
```

Use your current SSH port (`-p PORT`) if needed. After key login and password-based
sudo both succeed, type `VERIFIED` in the original provisioning terminal.

The script then disables root/password SSH, requires public-key authentication,
sets login umask 027, enables UFW with existing SSH ports allowed, and configures
fail2ban's journal-backed SSH jail. Five failures in ten minutes cause a one-hour
UFW ban. Existing keys and firewall rules remain. Removing a key from GitHub does
not revoke its previously imported server access.

If selected, unattended updates use existing allowed origins and daily APT timers;
automatic reboots are disabled. Vendor repositories are not automatically added to
allowed origins. Updates can still restart services. Provisioning does not rename
network interfaces, force `eth0`, disable IPv6, or change SSH listener ports.

Verify another new administrator connection after completion before closing your
original session. Backups live under `/root/provision-backup.*`. Only SSH
validation/reload failures have a targeted configuration restore; completed
package/account/firewall operations are not generally rolled back.

## 5. Continue as the administrator

Stay logged in as `admin` and use sudo for server changes. Use a checkout in that
user's home. If you provisioned with a scripts-only copy, clone the repository
as `admin` using the steps in section 2. The Go build needs the full checkout.
You do not need to rerun provisioning. System-wide history survives the change.

From a full repository checkout on the server:

```sh
cd ~/infra-scripts
sudo ./scripts/install-infra.sh
sudo ./scripts/install-nginx.sh
sudo ./scripts/install-php.sh 8.4
sudo ./scripts/install-mysql.sh
# If needed for frontend builds:
sudo ./scripts/install-nodejs.sh
```

The [infra installer](scripts.md#install-infrash) builds the shared CLI used by
Laravel setup and the dashboard. To skip installing Go on AMD64, replace
the installer step with [the matching binary in the checkout](workstation.md#full-management-with-the-downloaded-binary).
Refresh the binary after manual checkout updates.

## 6. Create and deploy the application

For a new Laravel site, continue with the
[Laravel deployment guide](laravel-deployment.md). For PHP/static/proxy alternatives,
see the [script reference](scripts.md#sitesh). After deploying a direct site, point
its DNS A record to the server and use `https.sh` to enable HTTPS.

Only publish an AAAA record after configuring and verifying an IPv6 listener and
route. The generated nginx site initially listens on IPv4. Tunnel sites bind to
`127.0.0.1:8080` and require a separately installed/configured connector.

## 7. Check health and recorded runs

```sh
sudo ./scripts/doctor.sh
sudo ./scripts/status.sh
sudo ./scripts/status.sh --json
```

[Operations and troubleshooting](operations.md) explains these reports and
recovery limits. Existing automated checks use local validation and mocks; they
do not establish that complete provisioning, external firewall behavior, or
cross-server migration has passed a live Ubuntu VM test.

Configuration references: [Ubuntu OpenSSH](https://ubuntu.com/server/docs/how-to/security/openssh-server/),
[UFW](https://ubuntu.com/server/docs/how-to/security/firewalls/),
[automatic updates](https://ubuntu.com/server/docs/how-to/software/automatic-updates/),
and fail2ban's upstream [jail settings](https://github.com/fail2ban/fail2ban/blob/master/config/jail.conf)
and [UFW action](https://github.com/fail2ban/fail2ban/blob/master/config/action.d/ufw.conf).

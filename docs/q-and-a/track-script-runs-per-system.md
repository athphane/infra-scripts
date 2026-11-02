# Track Script Runs Per System

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/a034880d-df74-443b-a0ba-01b422b63d3b>

Conversation date: 2026-10-30 (UTC). This is a historical Q&A record.
Personal environment details are replaced with neutral example values.
Questions otherwise have minor whitespace cleanup; large diagnostic pastes are
summarized where noted. Answers are the last assistant reply before the next
request; intermediate progress updates are omitted. Commands and completion claims
reflect that point in the conversation, not a fresh verification.

Read the [current guides](../README.md) before using historical commands.
In particular, database logins now use `NAME_user`, PHP requires a version and
uses `--require-all` for strict checking, and NGINX/MySQL use vendor repositories.
Older claims about repository remotes, privacy, packages and test results describe
what was reported then. Attachments are referenced, not copied; credential-bearing
attachment contents are excluded.

## 1. Question or request

So there's all this scripts that we can run right. I want to kinda have a way to know easily if a script was run on a particular system.

I am thinking maybe some kind of setting file in the `.config` directory of the server? Should it live in root? Or on the configured admin user?

This file would be the first place to check if a script was already run or not.

### Answer received

For these scripts, I’d use **`/var/lib/infra-scripts/`**, owned by root, rather than either user’s `.config` directory.

The scripts configure the whole server and run with root privileges. Their history should belong to the server and survive a change of administrator. `.config` is better suited to preferences; this is recorded state.

I’d keep a small JSON record for each script and target:

```text
/var/lib/infra-scripts/
  runs/
    provision.json
    install-nginx.json
    install-php-8.4.json
    install-docker-admin.json
    site-app.example.com.json
```

Targets matter: installing PHP 8.4 doesn’t mean PHP 8.5 was installed, and creating one site doesn’t mean another exists.

Each record should contain:

- Script name and target.
- Last attempt’s start time and result: running, succeeded, or failed.
- Last successful completion time.
- Script version or checksum.
- Relevant options, excluding passwords and other secrets.

**Check this first, but treat it as history, not proof of current configuration.** Someone could uninstall nginx after its installer succeeded. Your existing `doctor.sh` can check what is actually healthy now.

A successful record should only be written after the script’s work and verification finish. A failed rerun should preserve the previous success alongside the latest failure. Interrupted runs can remain marked as incomplete.

I’d initially make this informational: show “last completed on …” when rerunning, while preserving each script’s current rerun behavior. Automatic skipping can come later where it makes sense.

This fits naturally into shared helpers in `common.sh`, with a small `status.sh` command to display the server’s recorded history.

## 2. Question or request

this sounds solid to me. Update all scripts to work like this please.

### Answer received

Implemented across all operational scripts.

- Root-owned records in `/var/lib/infra-scripts/runs/`.
- Separate records per version, user, site, database, or mode.
- Failed reruns preserve the last successful timestamp.
- Existing cleanup and rerun behavior preserved.

View history with:

```sh
sudo ./scripts/status.sh
sudo ./scripts/status.sh --json
```

Copy the entire `scripts/` directory, including `lib/`.

New tracking tests and four existing test suites pass. The provision suite has an existing SSH-policy assertion failure, also reproduced on unchanged code.

## 3. Question or request

looks good. lets commit this.

### Answer received

Git is waiting for the GPG signing prompt in KDE. Complete that prompt to finish the commit.

## 4. Question or request

Commit no gpg key

### Answer received

Committed without GPG signing: `92bc06b` — `Track server script runs and add history status command`

Working tree is clean.

## 5. Question or request

Also so.

I've just got a fresh VPS for this.

What do I need to do start using this?

Give a sample setup by step instruction.

### Answer received

Here’s a sample setup for a **fresh Ubuntu 24.04 VPS**, using nginx, PHP 8.4, and MySQL.

Replace `SERVER_IP`, `YOUR_GITHUB_USERNAME`, and `app.example.com` with your values. This example creates `admin` as your administrator and `app` as a separate website user.

### 1. Prepare access

Before starting:

- Add your SSH public key to your GitHub account.
- Confirm you can SSH into the VPS using its initial account.
- Keep the VPS provider’s console available for recovery.
- If the provider has a firewall, allow your SSH port and TCP ports **80 and 443**.

The commands below assume your initial account is `root`. For a sudo-capable initial account, use its username and run provisioning with `sudo`.

### 2. Copy the scripts to the VPS

On your computer, from this repository’s directory:

```sh
scp -r ./scripts root@SERVER_IP:/root/infra-scripts
ssh root@SERVER_IP
```

On the VPS:

```sh
cd /root/infra-scripts
./provision.sh YOUR_GITHUB_USERNAME admin --web --security-updates
```

This sets up the administrator, SSH keys, swap, firewall, fail2ban, and automatic updates without automatic reboots.

### 3. Verify the new administrator

Provisioning pauses before applying SSH restrictions.

Open a **second terminal on your computer**:

```sh
ssh -o PreferredAuthentications=publickey \
    -o PasswordAuthentication=no \
    admin@SERVER_IP
```

Then verify password-based sudo:

```sh
sudo -k
sudo -v
```

Use the administrator password you set during provisioning.

Once both work, return to the original terminal and type:

```text
VERIFIED
```

After provisioning finishes, verify **another new SSH connection** as `admin` before closing your original session.

### 4. Copy the scripts into the administrator’s home

On your computer:

```sh
scp -r ./scripts admin@SERVER_IP:~/infra-scripts
ssh admin@SERVER_IP
```

On the VPS:

```sh
cd ~/infra-scripts
```

Keep the whole directory, including `lib/`.

### 5. Install your stack

```sh
sudo ./install-nginx.sh
sudo ./install-php.sh 8.4
sudo ./install-mysql.sh
```

If your applications need Node.js:

```sh
sudo ./install-nodejs.sh
```

You can use these individual installers without running `setup.sh`.

### 6. Create a website and database

```sh
sudo ./site.sh app.example.com app php direct 8.4
sudo ./database.sh app
```

This creates:

- A dedicated Linux user named `app`.
- The website directory `/srv/www/app.example.com`.
- A separate PHP-FPM pool.
- A MySQL database and application accounts.
- Database credentials in `/root/database-app.txt`, accessible through sudo.

Deploy your application **as `app`**, with its public files under:

```text
/srv/www/app.example.com/public/
```

For a quick test page:

```sh
sudo -u app tee /srv/www/app.example.com/public/index.php >/dev/null <<'PHP'
<?php
echo "Server is ready.\n";
PHP
```

### 7. Configure DNS and HTTPS

Create a DNS **A record** pointing `app.example.com` to `SERVER_IP`.

Only add an AAAA record after configuring IPv6 listeners; the generated nginx site initially listens on IPv4.

Once DNS reaches this VPS:

```sh
sudo ./https.sh app.example.com you@example.com
sudo certbot renew --dry-run
```

Visit:

```text
https://app.example.com
```

### 8. Check health and run history

```sh
sudo ./doctor.sh
sudo ./status.sh
```

For full history records:

```sh
sudo ./status.sh --json
```

History is stored under `/var/lib/infra-scripts/runs/`, regardless of which administrator runs the scripts.

These scripts have automated checks but haven’t yet been fully exercised on a fresh Ubuntu VM. Run each command separately, inspect failures before retrying, and keep the provider console available during provisioning.

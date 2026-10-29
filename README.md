# Small server scripts

A small alternative to `~/athphane-infra`: run explicit Bash commands on an existing
Ubuntu server. No inventory, Ansible, OpenTofu, Python environment, encrypted state,
or cloud credentials. Cloud servers, DNS, cloud firewalls and tunnels are managed manually.

These scripts target a **fresh Ubuntu server with systemd** and Ubuntu's own package
repositories. They are not a migration tool for an existing Forge-managed machine.
They have syntax/input checks but have **not yet been provisioned on a test VM**.

## Get started

Create the server and keep its provider console available. Copy `scripts/` to the
server and run the provision script as root (omit `sudo`) or from a sudo-capable
account:

```sh
sudo ./provision.sh YOUR_GITHUB_USERNAME YOUR_LOGIN_USERNAME
# For a server hosting publicly reachable websites:
sudo ./provision.sh YOUR_GITHUB_USERNAME YOUR_LOGIN_USERNAME --web
```

Both usernames are required. This installs basic utilities, imports your public
GitHub SSH keys, creates or reuses a normal login account, and sets up password-based
sudo. It pauses for you to verify a second key-only SSH login and sudo before it
disables root/password SSH and enables UFW. Enter the local account password only
in the server's `passwd` prompt. Keep the initial SSH session open until you verify
a new connection after completion.

UFW allows SSH by default; `--web` also allows TCP 80/443. Existing rules survive,
so inspect the final status. Provider firewalls remain manual. SSH uses its existing
ports. fail2ban reads SSH failures from the systemd journal and rejects traffic from
an address for one hour after five failures in ten minutes. Login shells use umask
027, and sudo requires a password with a five-minute cache. The script preserves
existing keys, so removing a key from GitHub does not revoke its server access.

Configuration backups are saved under `/root/provision-backup.*`. Provisioning is
not transactional: installed packages, users, and keys remain after an error. SSH
configuration is restored if its validation/reload fails; later errors may leave
SSH and UFW changes active. See the full header in `scripts/provision.sh` for exact
files, settings, prerequisites, rerun behavior, and recovery limits. Existing
custom SSH access policies or passwordless sudo grants require manual review.

The other scripts do not rewrite SSH or firewall rules. Tunnel-only servers need
no inbound web ports. Provisioning does not deploy applications or install the web
stack; continue below after logging in as your new administrator.

Copy this directory to the server, then SSH into it:

```sh
scp -r scripts user@server:~/infra-scripts
ssh user@server
cd ~/infra-scripts
sudo ./setup.sh
```

### PHP / Laravel

```sh
sudo ./site.sh app.example.com app php
sudo ./setup.sh mysql              # optional, once per server
sudo ./database.sh app
sudo ./https.sh app.example.com you@example.com
```

Point DNS at the server before running HTTPS. Certbot uses HTTP validation: port 80
must be publicly reachable and all published A/AAAA records must reach this server.
The generated listener is IPv4; add IPv6 listeners before publishing AAAA records.
Certbot configures redirects and scheduled renewal; check with `sudo certbot renew --dry-run`.
This differs from the old project's Cloudflare DNS validation and Origin CA support.

Deploy application files into `/srv/www/app.example.com` **as the `app` user**,
with public files in its `public/` directory. There is no automatic Git deployment.
For example, use `sudo -u app -H bash` for Composer/artisan commands. Read the
root-only `/root/database-app.txt` to populate your application's environment file;
keep that file private (`chmod 600`). Database passwords are generated locally and
never printed. If SQL fails halfway through, inspect the existing objects and retained
credential file before retrying; the script does not drop data or reset passwords.

Each site gets a distinct Linux user, private temporary/session directories, and its
own PHP-FPM pool. nginx gets group read access; other site users do not. PHP's
`open_basedir` restricts FPM file access to the site directory (not a full sandbox).
The application user owns its code; stricter read-only release deployments are manual.

PHP defaults to the installed CLI version. To use an already-installed alternative:

```sh
sudo ./site.sh other.example.com other php direct 8.4
```

The setup script uses Ubuntu's default PHP packages rather than managing a third-party
repository or promising multiple versions. Install additional versions separately.

### Static sites and reverse proxies

```sh
sudo ./site.sh docs.example.com docs static
sudo ./site.sh status.example.com status proxy direct http://127.0.0.1:3000
sudo ./https.sh docs.example.com you@example.com
sudo ./https.sh status.example.com you@example.com
```

The proxy command only accepts loopback HTTP upstreams. Its user argument is just a
label; it does not create an OS account. Static sites deny PHP source requests.

### Cloudflare Tunnel

```sh
sudo ./site.sh private.example.com private php tunnel
# Or: site.sh status.example.com status proxy tunnel http://127.0.0.1:3000
```

Install the tunnel connector using Cloudflare's server instructions. In the dashboard,
route the public hostname to `http://127.0.0.1:8080` and set its HTTP Host Header to
that hostname. Require HTTPS at the edge: tunnel configs tell PHP/upstreams the visitor
used HTTPS. Do not run `https.sh` for these sites. Client-IP restoration is not configured;
nginx will log the connector address. Direct sites log their connecting peer too.

### Docker

```sh
sudo ./setup.sh docker
cd /path/to/your/stack
sudo docker compose up -d
```

Own the Compose file yourself. Bind published ports explicitly, e.g.
`127.0.0.1:3000:3000`, then use a proxy site. Docker can bypass UFW; this replacement
does not validate Compose files or change Docker's global networking defaults.

## Editing and operations

- nginx: `/etc/nginx/sites-available/DOMAIN`; validate with `sudo nginx -t`, then
  `sudo systemctl reload nginx`. Add aliases to `server_name` and request certificates
  covering those aliases with Certbot yourself.
- PHP: `/etc/php/VERSION/fpm/pool.d/infra-USER.conf`; validate with
  `sudo php-fpmVERSION -t`, then `sudo systemctl reload phpVERSION-fpm`.
- Logs: `/var/log/nginx/DOMAIN.*.log` and `/srv/www/DOMAIN/logs/`.
  Configure rotation for the site's PHP log if needed.
- Disable a site: remove its symlink from `/etc/nginx/sites-enabled/`, validate nginx,
  and reload. Files, users, databases and pools are retained for manual cleanup.

Site creation refuses existing users/configs/directories. If a command fails partway
through, inspect the reported files and fix them manually; there is no transactional
rollback or reconciliation loop. Run commands sequentially.

Unlike the old project, this does not automate swap, Cloudflare IP
allowlists, Origin CA certificates, cloud resource lifecycle, or configuration drift.
Backups, workers, schedulers and release deployments are also outside this set (they
were roadmap items in the old project). Provisioning provides a basic SSH/login/firewall baseline, not a full OS hardening
audit. Set up OS security updates and backups as part
of operating the server. The old repository is untouched.

## Provision script checks

`bash tests/provision.sh` checks rejected inputs and uses an installed OpenSSH
parser to validate the generated policy, including precedence over permissive
cloud-image defaults. It requires `sshd` and `ssh-keygen`; it does not provision
the host or start an SSH daemon. Static analysis:

```sh
shellcheck -x -P scripts scripts/provision.sh tests/provision.sh
```

These checks do not replace a fresh Ubuntu VM test of SSH reconnection, sudo,
systemd, UFW, and an actual fail2ban ban/unban. That full provisioning test has
not been performed yet.

Configuration references: [Ubuntu OpenSSH guidance](https://ubuntu.com/server/docs/how-to/security/openssh-server/),
[Ubuntu UFW guidance](https://ubuntu.com/server/docs/how-to/security/firewalls/),
and fail2ban's upstream [jail settings](https://github.com/fail2ban/fail2ban/blob/master/config/jail.conf)
and [UFW action](https://github.com/fail2ban/fail2ban/blob/master/config/action.d/ufw.conf).

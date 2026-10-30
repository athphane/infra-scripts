# Small server scripts

Run explicit Bash commands to provision and manage an Ubuntu server.
Cloud servers, DNS, cloud firewalls and tunnels are managed manually.

See the [documentation guides](docs/README.md) for step-by-step server setup,
Laravel deployment, database and Docker operations, a complete script reference,
and the project's previous questions and answers.

These scripts target a **fresh Ubuntu server with systemd** and Ubuntu package
repositories, plus the official NGINX stable repository and PHP PPA where noted.
They are not a migration tool for an existing Forge-managed machine.
They have syntax/input checks but have **not yet been provisioned on a test VM**.

## Get started

Create the server and keep its provider console available. Copy `scripts/` to the
server and run the provision script as root (omit `sudo`) or from a sudo-capable
account:

```sh
sudo ./provision.sh YOUR_GITHUB_USERNAME YOUR_LOGIN_USERNAME
# For a server hosting publicly reachable websites:
sudo ./provision.sh YOUR_GITHUB_USERNAME YOUR_LOGIN_USERNAME --web
# Also enable scheduled updates using Ubuntu's existing origin policy:
sudo ./provision.sh YOUR_GITHUB_USERNAME YOUR_LOGIN_USERNAME --web --security-updates
```

`--security-updates` installs unattended-upgrades and enables daily APT timers,
while explicitly disabling automatic reboots. It preserves allowed origins:
Ubuntu's security defaults on fresh images, plus any existing custom policy.
Omitting the flag leaves existing update policy alone, including earlier runs.
Updates may restart services. Review eligible origins with `apt-config dump` and
schedule required reboots; the script reports `/var/run/reboot-required`.

Package installs wait up to five minutes for dpkg locks and retry downloads.
Repository errors abort rather than silently using stale indexes. An apt update
list-lock conflict still needs a retry after the competing process finishes.
Missing SSH host keys are generated without replacing existing keys. Basic
utilities include `ncdu` and `logrotate`; the distro rotation policy is retained.

Swap is configured automatically to `min(2 × RAM, 4 GiB)`, rounded up to MiB.
Existing active swap counts toward that target; any shortfall is created as
`/swapfile.infra` (mode 600) and added to `/etc/fstab`. Larger existing swap is
preserved. New swap files require ext4/XFS and leave at least 1 GiB of disk free.
Reruns reuse the file; a size mismatch or inactive swap in fstab stops for manual
review. Usable swap is slightly smaller than the allocated file due to its header.
No swappiness tuning or automatic disabling of existing swap is performed.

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

### Individual installers

These are independent, noninteractive entry points for a future orchestration
script. Run as root or with sudo and copy the entire `scripts/` directory, including
`common.sh` and `lib/`. Each exits nonzero on failure.

```sh
sudo ./install-nginx.sh
sudo ./install-php.sh 8.4
sudo ./install-nodejs.sh
sudo ./install-python.sh
```

NGINX uses the [official stable repository](https://nginx.org/en/linux_packages.html)
(over HTTPS, with a verified signing-key fingerprint and scoped APT pin), selecting
the current stable candidate rather than a hardcoded version. Both `setup.sh` and
`install-nginx.sh` use it. Supported Ubuntu suites are jammy, noble, and resolute
on amd64/arm64. Certbot tooling still comes from Ubuntu; Node.js includes npm
from configured APT repositories.

Before changing packages, the NGINX installer validates existing configuration
and saves `/etc/nginx` and its managed repository files under a printed
`/root/nginx-config.*` directory. It preserves existing configuration and enabled
sites, and gives fresh installs the `www-data`/`sites-enabled` layout that `site.sh`
requires. Existing installations must already use that layout. Installed dynamic
module packages stop the vendor switch for manual compatibility review; custom
modules also need review. It validates again before restarting and checks service
state. Package scripts may restart NGINX during installation. Failures do not roll
back packages or repository changes. Keep the backup for manual recovery.

NGINX's upstream version alone does not establish whether Ubuntu's package is
vulnerable: Ubuntu may backport security fixes. This installer chooses upstream
stable to track current releases. Adding its repository does not add nginx.org
to unattended-upgrades' allowed origins; schedule upgrades explicitly or review
that policy separately.

PHP requires an explicit major.minor version and registers
[Ondrej Sury's PHP PPA](https://launchpad.net/~ondrej/+archive/ubuntu/php). It installs
that version's CLI/FPM, Composer, and the broad deployment extension set listed in
its header/code. Availability depends on Ubuntu release and architecture.

The PHP installer detects built-in modules, maps grouped extensions to versioned
packages, and verifies the selected CLI and FPM module lists. `pcntl` is checked
only for CLI. By default, it installs available extension packages and reports
modules still missing from CLI/FPM without failing. A module may be unavailable
or disabled by existing configuration. Use `./install-php.sh 8.4 --require-all`
to require the complete set. Package, configuration, and service errors still fail.
Xdebug is installed and uses package defaults; production tuning is separate.
It does not migrate sites or explicitly change the default CLI, though package
installation can change automatic alternatives. Run the installer once per version.

Both PHP installation paths install [upstream Composer](https://getcomposer.org/download/)
at `/usr/local/bin/composer`, verifying the installer's SHA-384 checksum before
execution. Reruns refresh the compatible stable release. This avoids old Ubuntu
Composer libraries emitting deprecations under newer PHP. An existing
`/usr/bin/composer` is left intact; use `/usr/local/bin/composer` if your PATH still
selects the distro copy. The version check uses the selected PHP CLI and permits
root only for that check. Run application Composer commands as the site's user.

Python explicitly installs the **3.12 series** plus venv/pip support and leaves system
`python3` alone. Python 3.12 packages are available on Ubuntu 24.04; a missing
candidate on another release stops with guidance to configure a trusted source.

Nginx and PHP validate configuration and enable their services. Python verifies
virtual-environment creation. No installer configures applications or firewall
rules, invokes another installer, or reboots. Existing `setup.sh` retains its
combined web-stack, MySQL, and Docker behavior. Full details are in each script's
header. Fresh-server installation has not yet been tested on an Ubuntu VM.

### Interactive Laravel bootstrap

For a new site, automate site/user creation, a dedicated GitHub deploy key,
cloning, and MySQL database creation with:

```sh
sudo ./scripts/laravel.sh athfan.com athfan_com athphane/athfan.com 8.4
# Optional fifth argument: direct (default) or tunnel
```

Run from an interactive terminal after installing nginx, the selected PHP-FPM
version, MySQL, Git and OpenSSH. PHP defaults to the installed CLI version when
omitted. The site username is also the database name (maximum 27 characters);
the database login is `USERNAME_user`. Use a fresh site/user/database: existing
resources created outside this workflow are not adopted.

The script creates the site and its Linux user first, then generates an
unencrypted, per-site Ed25519 key under that user's `~/.ssh/`. It prints the public
key and the repository's GitHub deploy-key settings URL. Add it with **Allow write
access unchecked**, then type `continue`. Any other answer stops before cloning
or creating the database. SSH still asks you to verify GitHub's host key on the
first connection. Private keys and database passwords are never printed.

Git, SSH key generation and copying application files run as the site user. The
repository is cloned into `~/infra-checkout-DOMAIN` under that user's home, then
copied into `/srv/www/DOMAIN`, retaining its Git metadata for future pulls.
The checkout uses its dedicated SSH key without changing the user's SSH config.
Repositories containing top-level `tmp` or `logs` paths are refused because those
paths are managed by the site script. The staging checkout is retained.

Rerun the exact same command to resume completed stages without replacing the
key or overwriting a completed deployment. Root-only checkpoints live under
`/var/lib/infra-scripts/laravel/DOMAIN/`; run summaries live alongside other JSON
history records as `runs/laravel-DOMAIN.json`. `INFRA_STATE_DIR` applies to both.
If site or database creation fails halfway through, inspect and repair the
reported resources before removing that stage's `.started` checkpoint. Existing
objects are still refused by the child scripts; checkpoints do not reconcile
partial changes. An incomplete clone directory also requires manual inspection.

This command prepares the source and database, not a running application. It
does not edit `.env`, execute repository code, install dependencies, build assets,
run migrations/seeders, configure workers, or enable HTTPS. Continue deployment
as the site user using the database credentials in `/root/database-USERNAME.txt`.
Do not rerun `site.sh` or `database.sh` for the resources it created.

`bash tests/laravel.sh` checks the orchestration with isolated mock commands,
including the deploy-key gate, resume behavior, and partial database failures.
It does not provision a server or contact GitHub.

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

### Docker (rootless)

```sh
sudo ./install-docker.sh YOUR_LOGIN_USERNAME
# Then, as that user, without sudo:
docker compose up -d
```

This uses Docker's official repository and a user-owned rootless daemon, with
Compose/Buildx. It requires active UFW, enables user lingering for boot startup,
and masks the system Docker service/socket before package installation. It
refuses existing rootful workloads or conflicting distro packages; migration is
manual. No user is added to the privileged `docker` group.

Default published ports bind to loopback on the default bridge and new bridge
networks. Keep Compose bindings explicit, such as `127.0.0.1:3000:3000`, and use
host nginx for public HTTP/HTTPS. Existing networks and explicit public bindings
are unaffected. Rootless forwarding uses host listeners rather than rootful
Docker's UFW-bypassing DNAT path. Validate blocking from another machine: the
installer verifies rootless mode, not real external firewall reachability.

No low-port capability or user-namespace security relaxation is applied. Rootless
has storage, resource-control, client-IP, and privileged-workload limitations;
see [Docker rootless documentation](https://docs.docker.com/engine/security/rootless/)
and [limitations](https://docs.docker.com/engine/security/rootless/troubleshoot/).
This installer has not yet been exercised on an Ubuntu VM.

`setup.sh docker` remains the legacy **rootful** distro-package installer and can
bypass UFW. Use `install-docker.sh USER` for this rootless setup.

## Run history

Every operational entry point records its latest attempt under
`/var/lib/infra-scripts/runs/`. Directories are root-owned mode 700; JSON records
and lock files are mode 600. History belongs to the server, independent of the
administrator account or the directory containing these scripts.

```sh
sudo ./scripts/status.sh          # Human-readable summary
sudo ./scripts/status.sh --json   # Array of full records
sudo cat /var/lib/infra-scripts/runs/install-php-8.4.json
```

Records contain the script, target, selected non-secret options, UTC start/finish
times, exit code, result, last successful completion time, and a SHA-256 fingerprint
of the entry point plus shared shell helpers. Passwords, generated credentials,
Certbot email addresses, environment contents, and raw command lines are not saved.
There is one record per script/target, not an append-only audit log. For example:

- `provision.json`: server provisioning; records login user and flags as options.
- `setup-web.json`, `setup-mysql.json`, `setup-docker.json`: separate legacy modes.
- `install-php-8.4.json`, `install-python-3.12.json`: version-specific installs.
- `install-docker-ADMIN.json`: rootless Docker for a particular administrator.
- `site-DOMAIN.json`, `https-DOMAIN.json`, `database-NAME.json`: individual resources.
- `doctor.json`: latest health report, including its optional Docker user.

Scripts show the previous result and last success before proceeding. They still
run normally: history never automatically skips work or changes creation-only
refusals. An unsuccessful rerun retains the previous successful timestamp while
recording the latest failure. Same-script, same-target runs cannot overlap; this
does not make different administrative commands safe to run concurrently.

Argument, privilege, and platform checks happen before tracking starts. Once
tracking starts, failure to create the initial record stops execution before work
begins. Existing cleanup and SSH recovery still run before the final result is
saved. A failed final history write reports an error and makes an otherwise
successful command exit nonzero; completed server changes are retained.

Results are `running`, `succeeded`, or `failed`. Doctor additionally records
`warnings` for exit code 2, preserving its existing exit codes. SIGINT/SIGTERM
normally record failures (130/143). Power loss, SIGKILL, or inability to finalize
history can leave `running`; treat that as potentially incomplete and inspect
before retrying. Helpers and `status.sh` do not create their own records.

Missing history means **unknown**, including runs made before tracking was added.
A successful record describes past execution, not current configuration: use
`doctor.sh` to check live health. Include `/var/lib/infra-scripts/` in server
backups. `INFRA_STATE_DIR` can explicitly select another trusted state directory
for both writers and `status.sh`; use the same value consistently. The default is
recommended for servers.

`bash tests/runs.sh` exercises history in an isolated temporary copy, including
failures, cleanup, signals, concurrency, JSON escaping, permissions, status output,
and installer integration. It requires Python 3 on the development machine;
tracking on target servers does not require Python or jq.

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

These scripts do not automate Cloudflare IP
allowlists, Origin CA certificates, cloud resource lifecycle, or configuration drift.
Backups, workers, schedulers and release deployments are also outside this set.
Provisioning provides a basic
SSH/login/firewall baseline, not a full OS hardening audit. Configure updates with
`--security-updates` or manage them separately, and set up backups as part of
operating the server.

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

Automatic-update behavior follows [Ubuntu’s unattended-upgrades guidance](https://ubuntu.com/server/docs/how-to/software/automatic-updates/).

## Provisioning modules

`provision.sh` remains the public entry point. Its helpers in
`scripts/lib/provision/` define functions without running them when sourced:

- `packages.sh`: base packages and optional update tooling.
- `swap.sh`: RAM-based swap sizing and persistent swap setup.
- `user.sh`: GitHub keys, login account, and sudo policy.
- `ssh.sh`: port discovery, SSH hardening, and configuration restoration.
- `firewall.sh`: UFW, fail2ban configuration, and jail readiness.
- `updates.sh`: optional unattended-update policy and timers.

The entry point owns validation, locking, backups, temporary-file cleanup, the
login verification prompt, and execution order. Helpers document their arguments,
prerequisites, and shared state. Copy the entire `scripts/` directory to a server;
these internal modules are sourced helpers, not standalone provisioning commands.

The PHP installer skips PPA registration when an enabled Ondrej PHP binary source
already exists in an APT `.list` or `.sources` file, avoiding a redundant Launchpad
API request on reruns.

`bash tests/php.sh` checks enabled/disabled PPA detection, version-specific extension
package mappings, bundled modules, unavailable packages, module-name normalization,
and PHP argument parsing without installing packages.

`bash tests/docker.sh` checks rootless daemon configuration merging, loopback
defaults, backups, and invalid-JSON rejection with a mocked daemon validator.
It does not test actual rootless startup or external UFW behavior.

## Database installers

```sh
sudo ./scripts/install-mysql.sh
sudo ./scripts/install-postgres.sh
sudo ./scripts/install-redis.sh
# Or Valkey instead of Redis:
sudo ./scripts/install-valkey.sh
```

MySQL installs **8.4 LTS** from Oracle’s signed APT repository on Ubuntu
22.04/24.04 amd64, with an APT version pin that keeps upgrades within 8.4.
`setup.sh mysql` uses the same installer. The other database installers use
Ubuntu’s repository-default packages. Each binds its service to 127.0.0.1,
enables/restarts it, verifies health, and prints a root-only backup directory.
Redis and Valkey additionally enable protected mode. These are
fresh-server installers: rerunning can update packages and interrupt existing
connections. PostgreSQL requires exactly one `main` cluster and refuses ambiguity. Existing
authentication rules/passwords are preserved; custom credentials or ports can
make verification fail. No database data is deleted and no firewall ports are
opened. Failed runs retain completed changes and backups.

To upgrade an existing Ubuntu MySQL 8.0 installation, stop application writes/DDL
and run `sudo ./scripts/install-mysql.sh` again. It requires MySQL 8.0.35 or newer
(or an existing 8.4 server), working root socket authentication, and no accounts
using `mysql_native_password`. These accounts must first be migrated to
`caching_sha2_password`; the installer never changes passwords automatically.
Before installing MySQL packages, it saves `/etc/mysql` and managed APT files,
and takes a locked all-database dump including routines, events and users in
`/root/mysql-backup.*`. Failed dumps stop installation. Allow downtime for the
dump and the in-place upgrade/restart; keep applications stopped until verified.

This upgrade path is intended for simple standalone servers. For existing
application schemas, review [Oracle’s upgrade prerequisites](https://dev.mysql.com/doc/refman/8.4/en/upgrade-prerequisites.html)
first; the script does not run the MySQL Shell upgrade checker. It does not
configure replication or clusters. Downgrading an upgraded data directory to
8.0 is unsupported. The dump includes version-specific system tables: recovery
requires a matching-version server and a planned restore, rather than importing
all system tables into another major version.

`bash tests/mysql.sh` checks fresh installs, backup ordering/failures, version and
authentication guards, key verification, and repository candidate selection using
mocks. It does not perform a live Ubuntu package installation or data upgrade.

`database.sh NAME` creates a **MySQL-only** database named `NAME` and local
accounts named `NAME_user`, and saves that username as `DB_USERNAME`. Names may
contain lowercase letters, digits and underscores, must start with a letter,
and are limited to 27 characters to fit MySQL’s 32-character username limit.
PostgreSQL application roles and Redis/Valkey ACLs remain separate manual tasks. A fresh
Redis or Valkey instance is accessible to local users; protected mode is not user isolation.

## Moving a MySQL database between servers

For SSH key setup and the full A → B workflow, follow the
[server-to-server MySQL transfer guide](docs/mysql-server-transfer.md).

Use `mysql-backup.sh` to export one application database on server A, transfer
the compressed SQL file over SSH, and restore it into an existing database on
server B. No AI, remote database port, or shared MySQL password is needed.
Have the scripts available on both machines. Run the following from their
repository directories, replacing the database names, SSH users and hosts.

On **server A**, stop application writes, queue workers, scheduled writes and
schema changes for the final cutover, then export:

```sh
sudo ./scripts/mysql-backup.sh backup athfan_com "$HOME/athfan-com.sql.gz"

# Give your SSH login user access for the transfer; the file stays mode 600.
sudo chown "$(id -un):$(id -gn)" "$HOME/athfan-com.sql.gz"
```

On **your local machine**, copy from A to B through your SSH connections:

```sh
scp -3 admin@SERVER_A:~/athfan-com.sql.gz admin@SERVER_B:~/athfan-com.sql.gz
```

Or, if A already has SSH access to B, run this on A:

```sh
scp "$HOME/athfan-com.sql.gz" admin@SERVER_B:~/athfan-com.sql.gz
```

On **server B**, create the destination database/user with `database.sh` if they
do not already exist (the Laravel bootstrap already creates them), then restore:

```sh
# Only if the destination database/user have not been created:
sudo ./scripts/database.sh athfan_com

sudo ./scripts/mysql-backup.sh restore athfan_com "$HOME/athfan-com.sql.gz"
```

Restore prints the destination server/database and requires you to type the
database name. The default refuses a nonempty database. To replace an existing
one, keep B's app/workers offline and explicitly use:

```sh
sudo ./scripts/mysql-backup.sh restore athfan_com "$HOME/athfan-com.sql.gz" --replace
```

Replacement saves a root-only safety dump under
`/var/lib/infra-scripts/backups/mysql-NAME-before-restore-TIMESTAMP-PID.sql.gz`
before dropping/recreating the destination database. A failed safety backup
prevents replacement. Destination schema defaults and database-level grants are
preserved; database users/passwords are not copied from A or reset on B. Import
failure can leave partial data: keep the app offline, inspect the error, and
restore the safety dump with `--replace` if needed. No automatic rollback occurs.

Configure B's Laravel `.env` with **B's** credentials from
`/root/database-athfan_com.txt`, but retain the original production `APP_KEY`
from A when moving an existing app. After deploying the matching application
code and uploaded files, run as the site user on B:

```sh
sudo -iu athfan_com
cd /srv/www/athfan.com
php artisan optimize:clear
php artisan migrate --force
php artisan optimize
```

Verify the destination before switching traffic and bringing it out of
maintenance mode (`php artisan up`). Keep A from accepting new writes during
cutover. SQL does not include uploaded files, `.env`, code or Redis data; move
the application's persistent files separately.

The default authentication is local root over a Unix socket. If A uses password
authentication, create a root-owned mode-600 MySQL option file with a `[client]`
section containing `user`, `password`, and optional `host`/`port` or `socket`.
Edit it locally on that server; do not put passwords in shell arguments. Either
action accepts `--defaults-file /root/mysql-transfer.cnf`. This file is read by
MySQL, never sourced as shell code. No credentials are printed or put in run
records. Summaries use `runs/mysql-backup-NAME.json`, with backup/restore sharing
one target lock; `INFRA_STATE_DIR` also relocates safety backups.

Requires Oracle MySQL 8.0 or 8.4 and compatible MySQL clients on both ends.
Use matching versions or a supported upgrade direction; SQL is not a downgrade
or cross-fork migration tool. Backups use an InnoDB single-transaction snapshot,
include views/triggers/routines/events, and exclude accounts/grants and GTID
state. Non-InnoDB base tables are refused because they need a separate locking
strategy. See [MySQL's mysqldump documentation](https://dev.mysql.com/doc/refman/8.4/en/mysqldump.html).

Database names can differ between A and B for ordinary table data: the dump does
not select/create its source database. Explicit schema references and `DEFINER`
clauses in views/routines/events are retained, so review those before migrating
between database/account names. SQL executes with the selected MySQL account's
privileges; restore only trusted backups. Gzip validation detects transfer damage,
but does not prove SQL compatibility or authenticity. Files are compressed, not
encrypted at rest, and existing output files are never overwritten.

`bash tests/mysql-backup.sh` exercises export/import failure handling, corruption
checks, destination confirmation, safety snapshots and private credentials using
mock MySQL clients and real gzip files. Live cross-server migration remains
untested.

## Server health report

```sh
sudo ./scripts/doctor.sh
sudo ./scripts/doctor.sh --docker-user YOUR_LOGIN_USERNAME
```

The doctor leaves server configuration unchanged and continues after findings.
It writes its own run-history record like the other commands. It checks SSH authentication
defaults, UFW/IPv6, fail2ban, swap size/persistence, disk usage, reboot state, failed
systemd units, installed nginx/PHP/database services, PHP deployment extensions,
and standard database-port exposure. Optional Docker checks verify rootless mode
and system-service masking. Missing optional software is skipped.

Exit codes are `0` for no findings, `1` for failures, and `2` for warnings only.
Warnings include missing PHP extensions, disk usage at least 90%, insufficient
swap, pending reboot, and non-loopback listeners on standard database ports.
It does not test external firewall reachability, custom database ports, backup
restorability, application routes, or SSH Match-policy behavior. A failed check
can also mean a missing tool, custom authentication, or a timeout.

`bash tests/doctor.sh` tests reporting and continuing after failures. Installer
argument checks are covered by `bash tests/installers.sh`. Full database installation
and the doctor report on a provisioned Ubuntu VM remain untested.

Valkey is an alternative to Redis, installed through `valkey-server` and
`valkey-tools` from the configured Ubuntu repositories. Its configuration is
`/etc/valkey/valkey.conf`, with a managed `infra-local.conf` include and the
`valkey-server` systemd service. `doctor.sh` checks that service and `valkey-cli PING`.
The Redis and Valkey installers refuse each other when the alternative is
installed or running, since both use port 6379. Existing data is never migrated
or deleted automatically. No Redis-compatible binary symlinks are installed.
If packages are unavailable for the Ubuntu release/repositories, installation
fails with the normal missing-candidate message. See [Valkey installation](https://valkey.io/topics/installation/).

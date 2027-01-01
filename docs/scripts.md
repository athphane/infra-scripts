# Script reference

This reference covers every shell file under `scripts/` and `tests/`. Commands
assume a full repository checkout and a normal administrator using sudo on the
target Ubuntu host. Keep `scripts/` and `tui/` together.

Install the CLI before using `github-deploy.sh`, `laravel.sh`, `migrate-laravel.sh`,
`install-nginx-brotli.sh` or `web-performance.sh`. These scripts use the same
binary as the dashboard. On Linux AMD64, you can
[install the matching download in the checkout](workstation.md#full-management-with-the-downloaded-binary).
For a source build, run `sudo ./scripts/install-infra.sh` from the checkout
root, or build it directly with `(cd tui && go build -o infra-tui .)`.
Refresh the binary after updating the checkout.

Source files are linked from each entry for exact settings and package lists.

Operational scripts stop on errors and retain completed changes unless a specific
recovery action is described below. Run administrative commands sequentially;
per-target locks do not prevent different commands from changing the same service.
After initial validation, administrative entry points write server-wide run summaries.
`infra.sh` skips run history and `status.sh` only reads it; shared helpers do not start their own records.
`deploy-laravel.sh` runs as the site user and logs to its caller instead.
See [operations](operations.md) for record fields, paths, and failure handling.

## install-infra.sh

[Source](../scripts/install-infra.sh). Run once on Ubuntu from a trusted
administrator checkout. Protect the checkout and its parent directories from
untrusted writes because the dashboard runs as root.

```sh
sudo ./scripts/install-infra.sh
sudo infra
```

The installer builds the Go CLI as the checkout owner. It installs
`golang-go` and CA certificates through APT if Go is missing. The build
requires Go 1.26 or a Go 1.21+ bootstrap compiler with automatic toolchain
downloads enabled. Install a current Go compiler first on older distributions.
Initial toolchain and module downloads require internet access.

The `/usr/local/bin/infra` symlink follows this checkout. Keep the checkout
in place and rerun the installer after manual Git updates. Reruns accept a
matching link and refuse to replace an unrelated path.

## infra.sh

[Launcher](../scripts/infra.sh) · [Go CLI](../tui/cli.go).
Server inventory and management dashboard for Ubuntu with systemd.
Use [install-infra.sh](#install-infrash) to build it and install the shortcut.
Run from a trusted administrator checkout.

```sh
sudo ./scripts/infra.sh
sudo ./scripts/infra.sh inventory
sudo ./scripts/infra.sh inventory --json
sudo ./scripts/infra.sh sites
sudo ./scripts/infra.sh site example.com
sudo ./scripts/infra.sh workers
sudo ./scripts/infra.sh schedules
sudo ./scripts/infra.sh schedules example.com
sudo ./scripts/infra.sh services
```

Press **Enter** to inspect a site, **r** to refresh, **o** for site actions
or **g** for server administration. You can also open the site menu with
`sudo infra site example.com --interactive`. Site, worker and schedule lookups
accept aliases. Omit the domain for a server-wide worker or scheduler summary.

See the [dashboard screenshot](workstation.md#read-the-server-dashboard)
and [site details](workstation.md#inspect-a-site) for a worker outage example.

### Workstation

See the [workstation guide](workstation.md) for screenshots, SSH checks and troubleshooting.

From a local checkout on Linux with Go 1.26+ and OpenSSH, run
`./scripts/infra.sh` without sudo for the remote server picker. For a shortcut
on a workstation with `~/.local/bin` on PATH, run the following from the
repository root. Keep the checkout in place. Skip the link if a local
`infra` command is already installed.

```sh
(cd tui && go build -o infra-tui .)
mkdir -p ~/.local/bin
ln -s "$PWD/scripts/infra.sh" ~/.local/bin/infra
infra servers add web-01 web-a --group production
infra servers add web-02 admin@example.com --group staging
infra servers
infra
infra remote web-01
infra overview --group production
infra find www.example.com
infra servers remove web-02
```

Use an existing SSH alias or destination. Verify each host key first with
your usual SSH client. The picker does not contact servers on startup.
Names, groups and destinations live in `~/.config/infra/servers.json`
(under `$XDG_CONFIG_HOME` when set). Removing an entry only edits that file.
SSH resolves users, ports and keys using your normal configuration.

Press **Enter** for a read-only snapshot or **o** to open the installed dashboard over SSH using
`sudo /usr/local/bin/infra`. The server can prompt for sudo authentication.
Quit the dashboard to return to the picker. On the server, install the
shortcut from a trusted checkout with `sudo ./scripts/install-infra.sh`.
Running `sudo infra` still manages the machine where it runs.

**All sites** (`infra overview`) shows sites, backends, worker counts and
scheduler status by server. `infra find DOMAIN` matches a domain or alias
exactly. Both accept `--group NAME` and require noninteractive SSH and
permission to run `sudo -n /usr/local/bin/infra inventory --json`.
For `sites`, `workers`, `schedules` and `services`, add `--all` or
`--group NAME` to read the same inventory across registered servers.
See [scoped reports](workstation.md#inspect-workers-schedules-and-services)
for examples. Scoped schedules never invoke Artisan.

**Fleet monitoring** uses the separate [monitor permission](#monitoring).
Keep any passwordless sudo access limited to the exact reporting commands
and use an administrator-controlled checkout. Interactive management works
without either reporting permission. Reports keep available results when a
server fails. The CLI exits nonzero for incomplete reports or no match.

### Remote provisioning

Run `infra provision NAME HOST GITHUB_USER LOGIN --dry-run` on the workstation.
Add `--group NAME`, `--web` or `--security-updates` as needed. Follow the
[onboarding and recovery instructions](workstation.md#provision-a-fresh-ubuntu-vps)
before removing `--dry-run`. The workflow uses Git and interactive SSH,
preserves the second-login checkpoint and only registers the administrator
after dashboard installation. Use `--finish` for dashboard setup alone.

### Fleet maintenance

Run `infra versions` to compare dashboard checkouts with their origins and
`infra drift` to read each server's configuration changes. Both support
`--server NAME`, `--group NAME` or `--all`. For updates a scope is mandatory.
Use `infra update --all --dry-run` to preview, then follow the
[fleet maintenance guide](workstation.md#fleet-maintenance) for confirmed
fast-forwards and failure recovery.

### Management actions

Use `sudo infra manage ACTION [DOMAIN] [WORKER_GROUP]` in a terminal on
the server or `infra remote NAME ACTION [DOMAIN] [WORKER_GROUP]` on the
workstation. See [the action list](workstation.md#run-one-remote-action).
Both paths require interactive confirmation. For example, `sudo infra manage
doctor` opens the diagnostics confirmation. The direct `create-database`
action prompts for a name and runs [database.sh](#databasesh).

The interactive dashboard shows the target, account, arguments and effects
before running an operation. **Cancel** is selected by default. Choose **Confirm
and run** to proceed. Output streams to the terminal, then the dashboard
refreshes. Review failures before retrying because some steps can already have
taken effect. The plain reporting commands never start management actions.

- **Create site** uses [site.sh](#sitesh) for PHP, static and loopback HTTP
  proxy sites. Choose direct or tunnel exposure and optionally enter aliases.
  PHP and static sites start with an empty document root.
- **Server diagnostics** runs [doctor.sh](#doctorsh) and records its result.
  The dashboard distinguishes warnings from failures.
- Select a site, press **o** and choose **Manage site** for applicable actions. Direct sites
  can use [Configure HTTPS](#httpssh) to request a certificate for the site
  and aliases. Confirming accepts the CA terms and enables redirects and renewal.
  Check DNS and public port 80 first.
- **Control worker group** starts, stops or restarts a selected managed
  Supervisor group. Stopping leaves its autostart configuration intact.
  **Add worker group** starts real queue consumers with the default tuning
  from [laravel-worker.sh](#laravel-workersh). Use that script directly for
  custom timeouts, retries or changes to existing groups.
- **Install Nightwatch** sets up a [supervised agent](nightwatch.md) with a dedicated local endpoint and site-level controls.
- **Configure scheduler** installs or updates the managed minute-by-minute
  crontab entry with [laravel-scheduler.sh](#laravel-schedulersh).
- **Switch PHP version** lists other installed CLI and FPM versions. Choose
  a version and a local health check path, then review the
  [switch and rollback procedure](#switch-phpsh) before confirming.
- **Deploy Laravel** runs [deploy-laravel.sh](#deploy-laravelsh) as the site
  owner for an existing npm-based checkout. Enter the current branch. Migrations
  and worker restarts default to off. The site user needs working Git access
  and Composer, Node and npm on the system PATH. The dashboard temporarily
  exposes the deployment script and its reporting helper in a root-owned
  directory under `/run` so the site user needs no access to the administrator's
  checkout. The user's standard SSH configuration and optional reporting
  configuration apply. Deployment has no automatic rollback.

New worker groups, scheduler setup and deployment require a detected Laravel
application, a non-root owner and a known PHP version. Existing script
prerequisites and run-history rules apply.

### Monitoring

```sh
sudo ./scripts/infra.sh monitor
sudo ./scripts/infra.sh history example.com
sudo ./scripts/infra.sh failed example.com
./scripts/infra.sh fleet web-a web-b admin@example.com
```

**Monitor** prints an inventory snapshot, latest tracked scheduler exits, MySQL
backup ages and changed configuration paths. It does not bootstrap applications.
Use **g → Monitoring report** in the dashboard for backup ages and configuration changes.

**Scheduler history** shows up to 30 recent scheduler process exits in UTC.
For an existing site, select **Manage site → Configure scheduler** once to
upgrade the managed cron entry. Older entries still run without history.
Each completed invocation sends its app path and exit code to the system
journal under `infra-scheduler` using `/usr/bin/logger`. Results are filtered
by site UID and path, and retention follows journald. The site user can also
write these messages. Exit zero means the scheduler command returned successfully.
It does not establish whether a particular task ran or succeeded. Use application
logging for individual task outcomes.

**Failed queue jobs** runs `artisan queue:failed` on demand as the site user
with a 15-second timeout. It lists failures retained by the application's
configured provider. Like the schedule listing, it boots the app, and the output
can contain sensitive data. The CLI does not retry or delete jobs.

**Backup age** covers databases seen by [mysql-backup.sh](#mysql-backupsh).
Successful explicit backups save a private `mysql-backup-NAME.last` UTC
timestamp in the state directory. Restores and their safety dumps leave it
unchanged. For older runs, only a successful backup as the most recent action
provides a known timestamp. The report flags ages of 24 hours or more as a
daily-backup reminder. It does not check archive availability or recoverability.

**Configuration changes** compare file hashes against an explicit baseline.
After reviewing the server, select **g → Save baseline**, close the
comparison and confirm. Repeat after planned changes. The dashboard never
accepts changes automatically. The private `monitor-baseline.json` under
`/var/lib/infra-scripts` stores relative paths and digests for enabled nginx
files, managed PHP-FPM pools and Supervisor groups, and entire user crontabs
containing the scheduler marker. Standard nginx links to matching files in
`sites-available` track file contents. Other symlinks track the link target
only. Changes to file ownership or modes are outside this check.

**Fleet** uses the invoking account's SSH configuration. Run it locally without
sudo with one or more SSH aliases or destinations. Each server needs a known
host key, noninteractive authentication, the installed shortcut above and
permission to run `sudo -n /usr/local/bin/infra monitor` without prompting.
Keep the remote checkout and shortcut under trusted administrative control.
The command queries up to five servers concurrently with a 30-second limit
per host. A failed remote invocation gives a nonzero exit while preserving other
reports. Findings within a successful report do not change the exit code.

### Reading the inventory

- The overview shows CPU, one-minute load, memory, root disk usage, uptime and
  selected loaded systemd services. Inventory JSON reports memory and disk in
  bytes and load averages over 1, 5 and 15 minutes.
- Sites follow the enabled nginx layouts generated by `site.sh`. Custom layouts
  may be skipped. The backend column checks for a listening PHP-FPM socket or
  local IPv4 proxy port in the host network namespace. `unseen` means no matching
  listener was found. IPv6 dual-stack listeners may be missed. Static sites
  have no backend. These checks do not verify HTTP responses or external reachability.
  Certificate expiry comes from the configured local certificate via OpenSSL.
- Worker counts compare running Supervisor processes with configured processes
  for groups managed by `laravel-worker.sh`. An exclamation mark flags mismatches.
  Unknown means the configuration or live status could not be read.
- Scheduler status covers the site user's crontab and the cron daemon. It cannot
  establish that individual tasks succeeded. Selecting Scheduled tasks or
  supplying a domain to `schedules` boots Laravel as the site user and runs
  `artisan schedule:list` with a 15-second timeout. Application startup code
  can have side effects. Only use this option with trusted applications.
- Log views show up to 200 lines from the last 128 KiB of the newest matching
  file. Application and PHP logs are opened as the site user. Choose a worker
  group and process to view its log, even if Supervisor is offline.
  Logs and task arguments may contain secrets.
  Neither appears in the inventory JSON.

Run the offline tests without sudo from the checkout root.

```sh
(cd tui && go test ./...)
```

## provision.sh

[Source](../scripts/provision.sh). Interactive, root, Ubuntu/systemd, internet,
and initial SSH/provider-console access required.

```sh
sudo ./scripts/provision.sh GITHUB_USER LOGIN_USER [--web] [--security-updates]
```

Installs administration packages; fetches/validates GitHub public keys; creates or
reuses a normal Bash login user; merges keys; sets password-required sudo; creates
persistent swap targeting `min(2 × RAM, 4 GiB)`. Requires a second SSH/sudo login
and the literal `VERIFIED` before key-only/root-disabled SSH, UFW, and fail2ban.
`--web` allows TCP 80/443; otherwise only discovered SSH ports are added.
`--security-updates` enables daily unattended updates using existing allowed
origins without automatic reboot. Neither flag removes earlier configuration
when omitted. It preserves existing keys/firewall rules and refuses custom SSH
Match/Allow/Deny policy for review.

Managed files include `/etc/ssh/infra-provision.conf`, the leading Include in
`sshd_config`, `/etc/sudoers.d/99-infra-USER`, `/etc/profile.d/infra-login.sh`,
`/etc/fail2ban/jail.d/99-infra.local`, `/swapfile.infra`, `/etc/fstab`, and optional
`/etc/apt/apt.conf.d/99-infra-updates`. Backups: `/root/provision-backup.*`.
Reruns fetch/merge keys again and repeat verification. Targeted SSH restore covers
validation/reload failures, not a complete rollback. See [new-server steps](new-server.md).

## setup.sh

[Source](../scripts/setup.sh). Root, Ubuntu, systemd, APT/network access required.

```sh
sudo ./scripts/setup.sh
sudo ./scripts/setup.sh mysql
sudo ./scripts/setup.sh docker
```

No argument installs the combined web stack: upstream nginx through its installer,
Ubuntu's unversioned PHP CLI/FPM and baseline extensions, utilities/ACL support,
and verified upstream Composer. Use individual installers to choose PHP explicitly.
`mysql` delegates to the MySQL 8.4 installer. `docker` installs the legacy rootful
`docker.io`/`docker-compose-v2` packages and starts system Docker; it does not have
the rootless/UFW safeguards of `install-docker.sh`. Literal `web` is not accepted.
Reruns repeat installs and service actions. No site, DNS, firewall or app deployment.

## install-nginx.sh

[Source](../scripts/install-nginx.sh). No arguments. Requires root, Ubuntu/systemd,
APT/network access; accepts jammy/noble/resolute on amd64/arm64.

```sh
sudo ./scripts/install-nginx.sh
```

Validates existing config/layout, refuses installed dynamic-module packages,
backs up nginx and managed repository files under `/root/nginx-config.*`, verifies
the nginx.org signing-key anchor, adds its HTTPS stable repository and scoped
APT pin, and verifies package origin. Installs nginx plus Ubuntu Certbot tooling.
Preserves existing named sites, or creates the `www-data` and
`sites-enabled` layout on a fresh installation. Configures the enabled `default`
site to close unmatched HTTP connections (444) and reject unmatched HTTPS
handshakes on IPv4 and IPv6, including before a new site's certificate exists.
The previous default is included in the configuration backup. Refuses a default
file containing named sites or a custom default link; move those sites into
separate files first. Other custom `default_server` listeners must be reconciled
before installing the managed defaults. Validates before restarting and
checks service state. Rerunning switches an eligible existing install to the
upstream stable candidate; it does not upgrade the whole OS. Packages/repositories
remain after failure. [Troubleshooting](operations.md#nginx-upgrades).

When `infra-nginx-brotli` is installed, the installer first builds and validates
modules against the downloaded NGINX candidate. APT then upgrades NGINX and its
matching module package together. A failed module build stops before that upgrade.

## install-nginx-brotli.sh

[Source](../scripts/install-nginx-brotli.sh). Root, Ubuntu, installed nginx.org
NGINX, and network access required.

```sh
sudo ./scripts/install-nginx-brotli.sh
```

Installs compiler/development packages and builds the two Brotli modules as the
invoking administrator (or `nobody`). Uses the installed NGINX version and exact
configure arguments, pinned `google/ngx_brotli` source with a verified archive
checksum, and Ubuntu's shared Brotli library so its security updates apply.
Downloads the matching NGINX release source over HTTPS; only modules are built,
not a replacement NGINX binary. Tests module compatibility before installing the
local `infra-nginx-brotli` Debian package, which depends on the exact NGINX package
version. The cached package remains under `/var/lib/infra-scripts/brotli/`.

Does not activate the modules or reload services. Use `web-performance.sh` next.
Use `install-nginx.sh` for later NGINX upgrades so the matching modules are rebuilt.
The internal `--prepare-candidate OUTPUT_DIRECTORY` mode builds a package for that
upgrade without installing it. Removal of an active module package is refused
until its managed performance configuration is disabled.

## web-performance.sh

[Source](../scripts/web-performance.sh). Root, compiled infra CLI, NGINX 1.29.3+ with HTTP/2,
matching Brotli modules, installed PHP-FPM OPcache, and existing enabled PHP sites
required.

```sh
sudo ./scripts/web-performance.sh 8.4 example.com profile.example.com food.example.com
```

Enables origin HTTP/2 and Brotli globally (quality 5, minimum 1024 bytes), with
gzip fallback on selected sites. Hashed `/build/assets/` files get
`public, max-age=31536000, immutable`; other static files under build/css/js/fonts/
images get one-hour caching with revalidation. Missing assets return 404 rather
than reaching Laravel. Application responses, admin/login pages, uploads and
error responses retain their existing cache behavior. Static locations preserve
inherited security headers with `add_header_inherit merge`. Existing custom asset
locations require review. New PHP/static sites created by `site.sh` include the
managed asset snippet when it is present; proxy sites do not.

Tunes the selected PHP version's shared FPM OPcache to 192 MiB, 16 MiB interned
strings and 40,000 file slots. Timestamp checks remain enabled with two-second
revalidation; permission checks stay enabled across isolated site users. Disables
the JIT buffer and FPM Xdebug. CLI configuration is unchanged.

Backs up configuration under `/root/web-performance.*`, validates NGINX/FPM, and
reloads both services. Validation or reload failure restores the backed-up files
and reloads the previous configuration. Reruns overwrite the managed settings with
the same profile. Files: `/etc/nginx/conf.d/infra-performance.conf`,
`/etc/nginx/infra-modules/brotli.conf`,
`/etc/nginx/snippets/infra-static-assets.conf`, and
`/etc/php/VERSION/fpm/conf.d/99-infra-performance.ini`. The main nginx config and
selected site configs gain include statements; certificates and application
settings are preserved. OPcache is shared by every pool on that PHP version, so
review sizing against the server's memory before applying it elsewhere.

## setup-php-repository.sh

[Source](../scripts/setup-php-repository.sh). Root, Ubuntu and APT access required.

```sh
sudo ./scripts/setup-php-repository.sh
```

Configure Sury or migrate the deprecated Ubuntu PHP PPA without requesting
a PHP upgrade or FPM reload. The [migration guide](operations.md#php-repository-and-composer)
covers source backups, label changes and mixed source files. The server
doctor warns when it finds the old PPA.

## install-php.sh

[Source](../scripts/install-php.sh). Root, Ubuntu/systemd, APT/network required.

```sh
sudo ./scripts/install-php.sh 8.4
sudo ./scripts/install-php.sh 8.4 --require-all
```

Requires `major.minor` with no hardcoded version allowlist. Runs the same
[repository setup](#setup-php-repositorysh) automatically.
Installs versioned CLI/FPM/common and resolves the shared deployment extension
baseline against available versioned packages. Detects bundled modules rather
than forcing one package per extension; never falls back to another PHP version.
Verifies CLI and FPM modules (`pcntl` CLI-only), validates/reloads/enables that FPM
service, and installs checksum-verified Composer at `/usr/local/bin/composer`.

Missing modules are reported without failure by default; `--require-all` makes
that incomplete set fail. Package/config/service failures always fail. Existing
disabled modules remain disabled. Xdebug is excluded from the deployment extension
baseline and health checks; existing Xdebug installations are left unchanged.
Reruns may upgrade packages/Composer and affect other PHP packages; sites/pools
are not migrated.
No explicit CLI-default switch, though automatic alternatives can change during
installation. [PHP troubleshooting](operations.md#php-repository-and-composer).

## install-nodejs.sh

[Source](../scripts/install-nodejs.sh). No arguments; root, Ubuntu, APT required.
Resolves the latest stable release from [Node.js](https://nodejs.org/dist/index.json)
on each run (minimum Node 24; excludes prereleases), configures a scoped, signed
[NodeSource repository](https://github.com/nodesource/distributions), and installs
that exact release with bundled npm. Supports amd64/arm64. Fails if NodeSource
has not published that release or APT selects another version/origin, then checks
the installed `/usr/bin/node` version and runs its bundled npm.

Upgrades existing Ubuntu Node.js/npm in one APT transaction, removing conflicting
`libnode-dev` headers and replacing Ubuntu's standalone npm package. APT may also
remove dependent distro development packages. No purge or autoremove. Existing
NodeSource source definitions outside this script's `infra-nodejs.sources` must
be reconciled first. Reruns can upgrade majors; ordinary APT updates stay within
the configured major. No version manager, global tools, project dependencies or
dev server. User PATH can still select a different binary.

```sh
sudo ./scripts/install-nodejs.sh
```

## install-python.sh

[Source](../scripts/install-python.sh). No arguments; root, Ubuntu, APT required.
Installs `python3.12` and `python3.12-venv`, verifies version and pip in a temporary
venv, then removes that venv. Repository candidates must exist (Ubuntu 24.04
provides them); no third-party repository is added. Leaves system `python3`
unchanged. Reruns install available patch updates. Create app venvs as app users.

```sh
sudo ./scripts/install-python.sh
# Later, as the application user in the project:
python3.12 -m venv .venv
```

## install-mysql.sh

[Source](../scripts/install-mysql.sh). No arguments; root, Ubuntu 22.04/24.04
amd64, systemd and APT/network required.

```sh
sudo ./scripts/install-mysql.sh
```

Installs Oracle MySQL 8.4 LTS with fingerprint-verified HTTPS APT source and an
8.4-only version pin. Existing servers require working root socket access,
MySQL 8.0.35+ or 8.4, and no `mysql_native_password` accounts. Saves configuration,
managed APT files, and a locked all-database dump including users/routines/events
under `/root/mysql-backup.*` before MySQL package installation. Failed dumps abort.
Writes `/etc/mysql/mysql.conf.d/90-infra-local.cnf` for both MySQL and MySQL X
loopback binding, validates configuration, enables/restarts, and verifies version
and effective bindings. Does not change passwords or create app databases.
Reruns update within 8.4 and restart. Plan downtime; no automatic rollback or
in-place downgrade to 8.0. [Database guide](databases.md).

## install-postgres.sh

[Source](../scripts/install-postgres.sh). No arguments; root, Ubuntu/systemd, APT.
Installs repository-default PostgreSQL/client/contrib. Requires exactly one cluster
named `main`, backs up its config under `/root/postgres-config.*`, sets
`listen_addresses=127.0.0.1` via `pg_conftool`, enables/restarts that cluster,
and verifies settings/readiness using the postgres OS user's socket access.
Preserves `pg_hba.conf`, credentials, roles, ports and data. Reruns may update and
restart; ambiguous clusters or customized auth can fail checks. Does not perform
major migration or create application roles/databases.

```sh
sudo ./scripts/install-postgres.sh
```

## install-redis.sh

[Source](../scripts/install-redis.sh). No arguments; root, Ubuntu/systemd, APT.
Installs repository-default `redis-server`/`redis-tools`. Refuses installed/running
Valkey, backs up config under `/root/redis-config.*`, and appends a final managed
include `/etc/redis/infra-local.conf` setting loopback binding and protected mode.
Enables/restarts `redis-server`; checks PING and effective config on 6379. Reruns
can upgrade/restart. Preserves data/auth settings; custom auth/ports can fail
verification. No app ACLs/passwords or migration of Valkey data.

```sh
sudo ./scripts/install-redis.sh
```

## install-valkey.sh

[Source](../scripts/install-valkey.sh). Same requirements and approach as Redis,
using `valkey-server`/`valkey-tools`, `/etc/valkey/valkey.conf`, managed
`/etc/valkey/infra-local.conf`, service `valkey-server`, and
`/root/valkey-config.*` backups. Refuses installed/running Redis; no automatic
replacement, data migration or Redis compatibility symlinks. Configured
repositories must provide the packages. Loopback/protected mode is not isolation
from other local users; configure ACLs separately.

```sh
sudo ./scripts/install-valkey.sh
```

## install-docker.sh

[Source](../scripts/install-docker.sh). Root, Ubuntu/systemd, an existing normal
user with home and at least 65536 subordinate UIDs/GIDs, active UFW with IPv6
protection, APT/network required.

```sh
sudo ./scripts/install-docker.sh admin
```

Installs official Docker Engine, rootless extras, Compose and Buildx. Refuses
conflicting distro packages, active rootful service/socket and other Docker APT
sources. Masks system Docker before package installation, enables user lingering,
configures/starts the user's daemon/context and verifies rootless mode. Merges
`~/.config/docker/daemon.json` with backups and loopback defaults for newly created
bridge-network publishing. Existing networks/explicit public bindings are
unaffected. No privileged docker-group membership, low-port capability or kernel
relaxation. Reruns upgrade/restart that daemon; completed changes/masks remain on
failure. [Rootless Docker guide](docker.md).

## docker-access.sh

[Source](../scripts/docker-access.sh). Root, Docker CLI, jq, acl and an existing
active rootless Docker user service with `Type=notify` required. Both accounts
must be normal local users with owned home directories.

```sh
sudo ./scripts/docker-access.sh OWNER ADMIN [--use]
```

Grants ADMIN full access to OWNER's Docker daemon through named runtime/socket
ACLs. Creates ADMIN's `rootless-OWNER` context; `--use` selects it. Existing
contexts pointing elsewhere are refused. Writes a separate per-admin service
drop-in to restore ACLs on future starts and reloads the user manager without
restarting Docker. Reruns preserve unrelated configuration and back up a changed
managed drop-in. No package installs, daemon migration or container restarts.
Repeat for each Docker owner; a context lists only one daemon's containers.
See [administrator access and revocation](docker.md#give-the-main-administrator-access).

## site.sh

[Source](../scripts/site.sh). Root, nginx with the expected Ubuntu-style layout,
www-data and systemd required; PHP mode also requires the selected FPM installed.

```sh
sudo ./scripts/site.sh DOMAIN USER php|static|proxy [direct|tunnel] [PHP_VERSION|UPSTREAM] [--alias DOMAIN]...
# Add names to an installed site:
sudo ./scripts/site.sh DOMAIN --alias ADDITIONAL_DOMAIN [--alias ADDITIONAL_DOMAIN]...
```

| Argument | Meaning |
| --- | --- |
| `DOMAIN` | Lowercase hostname containing a dot; basic validation, no DNS lookup |
| `USER` | Starts with a lowercase letter, then lowercase letters/digits/underscores; max 31 |
| Type | `php`, `static`, or `proxy` |
| Exposure | `direct` by default; explicitly supply it to use the fifth argument |
| Fifth | Installed PHP major.minor (defaults to CLI version); required loopback HTTP upstream for proxy; ignored for static |
| `--alias DOMAIN` | Repeatable additional hostname serving the same app; shares the primary domain's config, user, directories and logs |

PHP/static create a dedicated user with a Bash home and no password, plus
`/srv/www/DOMAIN/{public,logs}` mode 750 and private `tmp`/`tmp/sessions` mode 700.
Adds www-data to that user's group for reading. PHP writes
`/etc/php/VERSION/fpm/pool.d/infra-USER.conf` running as USER:USER, with socket
`/run/php/infra-USER.sock` owned by www-data, mode 0660. Pool is ondemand,
max_children 10, idle timeout 10s, max_requests 500; limits execution to `.php`,
sets site-only open_basedir, private temp/sessions and `logs/php-error.log`.
This is process ownership separation; open_basedir is not a security sandbox.

All modes write `/etc/nginx/sites-available/DOMAIN` and its enabled symlink, set
`server_name` to the primary domain and its aliases, configure
per-primary-domain nginx logs, deny dot-paths except `.well-known/`,
then validate/reload. PHP pools allow 32 MiB per file. PHP and nginx allow
33 MiB per request for multipart overhead. Static and proxy sites keep a
32 MiB request limit. Direct listens on IPv4 port 80; tunnel on 127.0.0.1:8080,
reporting HTTPS to PHP/proxy upstreams. Configure tunnel/Host header/edge TLS
separately. PHP routes through `public/index.php`; static returns 404 for missing
files and blocks PHP. Proxy forwards HTTP/WebSocket headers to
`http://127.0.0.1:PORT` and creates no user/directories or app process. Port range
and upstream readiness are not validated.

```sh
# Alternatives; do not create the same site more than once:
sudo ./scripts/site.sh example.com example_com php direct 8.4
sudo ./scripts/site.sh docs.example.com docs static
sudo ./scripts/site.sh status.example.com status proxy direct http://127.0.0.1:3000
sudo ./scripts/site.sh private.example.com private php tunnel 8.4
# One app that routes both the main domain and its admin subdomain:
sudo ./scripts/site.sh example.com app php direct 8.4 --alias admin.example.com
```

Creation refuses existing users/site dirs/configs. On nginx validation failure
only the new enabled symlink is removed. Other partial objects remain.

For an installed site, omit USER/type and pass `--alias`. Existing names are
preserved, duplicates are ignored, and names already declared in another enabled
site or `conf.d/*.conf` are refused. Alias-only mode backs up the config alongside
the original as `DOMAIN.backup.*`, validates and reloads nginx, and restores it
if validation/reload fails. It supports single-line `server_name` declarations
containing the primary domain, including Certbot's HTTP/HTTPS blocks; custom
layouts require manual editing. Rerunning with already configured aliases is a
no-op. No user, pool or application files are created in this mode.

```sh
sudo ./scripts/site.sh example.com --alias admin.example.com
sudo ./scripts/https.sh example.com you@example.com
```

Run these commands sequentially: adding nginx names does not expand an existing
certificate. Each name must have DNS pointing at this server and allow public
HTTP validation before running `https.sh`. Aliases serve the same application;
create separate sites if the names need different apps or document roots.
Other configuration changes remain manual. No app deployment, DNS, firewall,
database, worker or certificate setup is performed by `site.sh`.

## set-upload-limit.sh

[Source](../scripts/set-upload-limit.sh). Run as root for enabled PHP sites
created by `site.sh`. Use the primary domain for one site or `--all` for every
managed site. Aliases share the same limit.

```sh
# Preview the default across all sites or a custom size for one site
sudo ./scripts/set-upload-limit.sh --all --dry-run
sudo ./scripts/set-upload-limit.sh example.com 64 --dry-run

# Allow 32 MiB per file and 33 MiB for the whole request
sudo ./scripts/set-upload-limit.sh example.com

# Or set a different per-file limit in whole MiB
sudo ./scripts/set-upload-limit.sh example.com 64

# Set every enabled managed PHP site to 32 MiB, or specify a size
sudo ./scripts/set-upload-limit.sh --all
sudo ./scripts/set-upload-limit.sh --all 64
```

`--dry-run` compares the proposed configurations with the current files and
shows each site's current PHP `upload_max_filesize` and the proposed limit.
For pools without an explicit value, it reads the matching PHP-FPM version's
default with `php-fpmVERSION -i` and marks it as inherited. If that lookup
fails, it shows `unknown`. Request and application limits may be lower.

The preview uses temporary files and skips backups,
run history, service configuration tests and reloads. Remove `--dry-run` to
apply the changes.

`--all` replaces existing limits, including higher custom limits. It scans
enabled nginx configurations for `/run/php/infra-USER.sock` FastCGI targets.
Disabled sites, static sites, reverse proxies and unrelated sockets are skipped.
An ambiguous pool or unsupported layout on a matching site stops the batch
before any live edits. Backups are grouped by primary domain. Each affected
PHP-FPM version reloads once, followed by nginx. If validation or reload fails,
the script restores all changed sites together.

The script finds the PHP-FPM pool from the nginx socket and requires one
matching pool and one numeric nginx body limit. It sets `upload_max_filesize`
to the requested size and adds 1 MiB for form data to both `post_max_size`
and `client_max_body_size`. All files in one request share that request limit.
Application validation and upstream proxy limits still apply.

The script checks both configurations before and after editing. It prints the
backup directory under `/var/lib/infra-scripts/` and reloads PHP-FPM and nginx.
If validation or reload fails after editing, it restores both files and retries
the reloads if they had started. An unchanged site skips backups and reloads.
Run sequentially with other server configuration changes.

## github-deploy.sh

[Source](../scripts/github-deploy.sh). Interactive terminal, root, compiled infra CLI, Git and OpenSSH required.
Run against an existing checkout:

```sh
sudo ./scripts/github-deploy.sh /srv/www/food.example.com
```

Detects the checkout's Linux owner and GitHub repository, then runs key/config/Git
operations as that user. Uses `~/.ssh/github_deploy` by default, reusing an existing
key pair. Creates a new unencrypted Ed25519 pair only when neither file exists.
Pass an absolute key path as the second argument to use another key. Partial or
symlinked key pairs/configs are refused; existing private keys are not replaced.

Maintains a `Host github.com` block in that user's `~/.ssh/config`, with the chosen
identity, `IdentitiesOnly yes`, and normal interactive host-key verification.
Preserves other entries and backs up changed SSH configuration beside the file.
Converts a GitHub HTTPS origin to SSH and removes checkout-local `core.sshCommand`
overrides. Legacy SSH aliases of the form `github.com-iuser_NUMBER` are recognized
and normalized to `github.com` after confirmation, without requiring the old
account's SSH config. One GitHub deploy key per Linux user is intended for isolated sites;
multiple repositories with different keys under one user need SSH host aliases.
Other providers, including this project's Gitea origin, are refused.

Prints the public key and the repository's GitHub deploy-key settings URL, then
waits for you to add it and type `continue`. Only after confirmation does it
apply the SSH configuration and origin changes, then verify repository access
with `git ls-remote`. Cancellation or closed input leaves the key ready for a
rerun, without changing the SSH config or Git remote. Reruns reuse the key and
ask for confirmation again. Failed authentication returns a failure for review.
Does not register the key, fetch/pull application code, or change another user's
SSH configuration. Host-key verification remains interactive when needed.

## deploy-laravel.sh

[Source](../scripts/deploy-laravel.sh). Run as the non-root checkout owner, with
Git/OpenSSH, `flock`, Composer, Node/npm and `/usr/bin/phpVERSION` installed.

```sh
bash /opt/infra-scripts/scripts/deploy-laravel.sh /srv/www/example.com main 8.4
bash /opt/infra-scripts/scripts/deploy-laravel.sh /srv/www/example.com main 8.4 --migrate --queue-restart
```

Arguments are `CHECKOUT BRANCH PHP_VERSION`. Use `auto` for the version to
follow the isolated site owner's single managed PHP-FPM pool. Requires an absolute checkout root,
the matching checked-out branch, a clean working tree, configured untracked `.env`,
Composer lockfile and an npm app with a lockfile and `build` script. Refuses root,
detached HEAD, local commits ahead of/diverged from origin and incoming tracked
`.env`. Fetches and fast-forwards from `origin`, installs production Composer
dependencies, runs `npm ci --include=dev` and `npm run build`, then Artisan
optimization. Uses the selected PHP for Composer/Artisan and a temporary PATH shim
for hooks invoking bare `php`; leaves the system PHP default unchanged.

`--migrate` runs forced noninteractive migrations after the build, before
optimization. `--queue-restart` or `--horizon-terminate` signals existing workers
after optimization; choose one, with its process manager already configured.
Defaults perform neither migrations nor worker restarts. Git fetch uses batch
SSH and strict host-key checking through the user's existing SSH config.

A nonblocking checkout lock in Git metadata prevents simultaneous invocations.
Reruns repeat the deployment even when Git is already current. Stops on failure
without rolling back completed steps. No maintenance mode, release directories,
provisioning, environment rewrites, service reloads or root-level run history.
Use Actions logs and the printed deployed SHA. See the [setup guide](push-to-deploy.md)
and [sample workflow](../examples/github-actions/deploy-laravel.yml).

## switch-php.sh

[Source](../scripts/switch-php.sh). Use the primary domain of an existing
Laravel site created by these scripts. Install the target CLI, FPM and
extensions first. Keep the old version installed for rollback.

```sh
sudo ./scripts/install-php.sh 8.5
sudo ./scripts/switch-php.sh example.com 8.5 /up
```

The optional path defaults to `/`. Choose a Laravel route that responds locally
with HTTP 2xx or 3xx before and after the change. The check uses loopback with
the site's hostname, including tunnel port 8080 or verified HTTPS as configured.
It does not follow redirects. Prefer a dynamic endpoint such as `/up` if
available. Plan for a brief interruption while the socket changes hands.

The switch requires a dedicated owner, one managed pool, running FPM services,
installed Composer dependencies and a working app. It checks production
platform requirements with the target CLI and FPM ini settings, runs Artisan as
the site owner and checks for worker signal extensions. Run it while the
deployed release supports both versions, before deploying code that requires
the newer one. Avoid concurrent service or configuration changes.

The script moves the pool intact, reloads both FPM services and waits for the
site socket. Other pools on those services also reload. Nginx configuration
and the system CLI default stay unchanged. Managed Supervisor groups must be
running and will restart. The managed scheduler block retains its other
settings. Check Horizon, custom services, external deployment pins and optional
FPM restart permissions separately. See [push-to-deploy](push-to-deploy.md).

On failure during the switch, the script attempts to restore the affected
configuration and services. Inspect the printed root-only backup under
`/var/lib/infra-scripts/switch-php-DOMAIN.*` if recovery fails or the process
is killed. Rollback cannot undo application side effects or processed jobs.
To downgrade later, run the same command with the earlier compatible version.

## laravel.sh

[Source](../scripts/laravel.sh). Interactive terminal, root, Git/OpenSSH, nginx,
PHP-FPM and MySQL prerequisites required.

```sh
sudo ./scripts/laravel.sh DOMAIN USER OWNER/REPO [PHP_VERSION] [direct|tunnel]
```

USER must also fit a database name (max 27). Version defaults to CLI PHP;
exposure defaults to direct. Creates the site/user, generates a per-site
unencrypted Ed25519 deploy key, prints its public key/GitHub settings URL, waits
for `continue`, clones/copies as the site user, then creates its MySQL database.
The site's `~/.ssh/config` selects its key automatically; no checkout-local SSH
command override is stored.
Requires root-level `artisan` and `composer.json` and refuses reserved `tmp`/`logs`.
Keeps the staging checkout. Saves root-only checkpoints bound to the original
arguments under `/var/lib/infra-scripts/laravel/DOMAIN`. Exact reruns skip finished
stages; partial site/database stages require manual review. Does not adopt
manually created resources or overwrite a completed deployment. No `.env`,
dependencies, builds, migrations, workers, or HTTPS. [Deployment steps](laravel-deployment.md).

## install-supervisor.sh

[Source](../scripts/install-supervisor.sh). No arguments. Requires root,
Ubuntu/systemd and APT access.

```sh
sudo ./scripts/install-supervisor.sh
```

Installs Ubuntu's Supervisor package, enables/starts the packaged service and
checks its control connection using `/etc/supervisor/supervisord.conf` explicitly.
Preserves existing configuration and creates no workers. Reruns may upgrade the
package; package-maintainer scripts may restart existing workers. Use
`laravel-worker.sh` separately. [Worker guide](laravel-workers.md).

## laravel-worker.sh

[Source](../scripts/laravel-worker.sh). Root, installed/running Ubuntu Supervisor,
a non-root site user, configured Laravel with dependencies, and versioned PHP CLI
with pcntl/posix required.

```sh
sudo ./scripts/laravel-worker.sh USER /absolute/app/path PHP_VERSION CONNECTION \
  [--name NAME] [--queue QUEUES] [--processes N] [--timeout SECONDS] \
  [--stopwaitsecs SECONDS] [--tries N] [--sleep SECONDS] [--backoff SECONDS] \
  [--max-time SECONDS] [--memory MB] [--visibility-timeout SECONDS]
```

Optional standalone worker setup; never called by bootstrap, migration or stack
setup. Bootstraps Laravel as USER to check the selected connection's effective
driver and retry timing, including cached config. Supports database, redis,
beanstalkd and SQS; SQS requires the actual AWS visibility timeout. Requires a
five-second gap above the worker timeout, a larger stop grace period, and finite
or null Redis blocking. See the [worker guide](laravel-workers.md) for defaults,
input restrictions and job-level timeout overrides.

Writes one marked `/etc/supervisor/conf.d/infra-laravel-USER-NAME.conf`, with
site-user identity/home, explicit PHP, automatic restarts, process-group shutdown,
and private per-process rotating logs. Starts processing real jobs. Reruns update
only that group, backing up changed files under `/var/lib/infra-scripts/backups/`.
Refuses unmarked/symlinked configs; restores configuration rejected by `reread`.
Later apply/health failures retain configuration and backups. Identical config
is left intact, and an intentionally stopped unchanged group is not resumed.
Does not manage Horizon or stop other existing workers; reconcile those before
use. No app env changes, migrations, backend installs or daemon-wide restart.

## laravel-scheduler.sh

[Source](../scripts/laravel-scheduler.sh). Root, an existing non-root site user,
deployed Laravel dependencies, versioned PHP CLI, `crontab`, `runuser` and a
running Ubuntu `cron.service` required.

```sh
sudo ./scripts/laravel-scheduler.sh USER /absolute/app/path PHP_VERSION
```

Standalone optional installer; not called by the bootstrap, migration or stack
setup. Adds `schedule:run` every minute to USER's own crontab using
`/usr/bin/phpVERSION`. Does not execute Artisan during setup. Paths accept only
letters, digits, slashes, dots, underscores and hyphens. Discards scheduler
stdout/stderr and records the scheduler exit via logger. See [monitoring](#monitoring).

Preserves unrelated entries and manages one marked block per isolated user.
Reruns update the block; identical reruns do not write. Refuses unmarked Laravel
scheduler entries, malformed markers and crontab read errors. Before each change,
saves the previous table mode 600 under `/var/lib/infra-scripts/backups/`.
Installs no packages or services. Disable existing systemd schedulers and
system-wide duplicate cron jobs separately before use. Remove the marked block
with `sudo crontab -u USER -e`. [Scheduler setup](laravel-deployment.md#optional-enable-laravels-scheduler).

## migrate-laravel.sh

[Source](../scripts/migrate-laravel.sh). Root; exports an installed Laravel site
and imports its private bundle into a fresh nginx/PHP-FPM/MySQL destination.

```sh
sudo ./scripts/migrate-laravel.sh export SOURCE_PATH BUNDLE_DIRECTORY [PHP_VERSION]
sudo ./scripts/migrate-laravel.sh import DOMAIN USER BUNDLE_DIRECTORY [--alias DOMAIN]...
```

Uses `site.sh`, `database.sh` and `mysql-backup.sh`. Bundles contain files,
original `.env`, SQL and checksums; copy them directly over SSH or relay them
through your workstation. Preserves the original app key and service settings,
generates fresh database credentials, fixes upload paths, regenerates caches and
checks the staged homepage. Source stays live; destination stays in maintenance.
Rejects damaged/unsafe bundles and existing destination resources. Partial imports
retain private recovery files under `/var/lib/infra-scripts/migrations/` and are
not automatically resumed. Requires matching PHP/architecture, local Oracle MySQL
8.0/8.4 and file maintenance mode. No schema migrations, seeders, worker/container
startup, external storage copies, DNS or certificate changes. See the
[migration guide](laravel-migration.md) for prerequisites, transfers and cutover.

## database.sh

[Source](../scripts/database.sh). Root, working MySQL administrative client
connection and openssl required. No password argument.

```sh
sudo ./scripts/database.sh example_com
```

NAME starts with a lowercase letter, contains lowercase letters/digits/underscores,
and is at most 27 characters. Creates utf8mb4 database NAME and local accounts
`NAME_user@localhost` and `NAME_user@127.0.0.1` with a shared 48-hex-character
random password. Grants are limited to the exact database, including literal
underscore handling. Saves mode-600 `/root/database-NAME.txt` with connection
keys, printing only its path. Uses mysql's default client configuration, so
option files can influence administration. Creation-only; refuses existing DB,
username at any host, or credential file. SQL failure can leave partial objects
and the already-written credentials. No app `.env` edits or password rotation.

## mysql-backup.sh

[Source](../scripts/mysql-backup.sh). Root, compatible Oracle MySQL 8.0/8.4
clients/server, gzip/coreutils required. Restore additionally requires a terminal.

```sh
sudo ./scripts/mysql-backup.sh backup NAME /absolute/path/backup.sql.gz
sudo ./scripts/mysql-backup.sh restore NAME /absolute/path/backup.sql.gz [--replace]
```

Either action accepts `--defaults-file /absolute/path/client.cnf`; it must be a
regular root-owned file with no group/other access. Default is root via socket,
ignoring normal MySQL option files. Refuses system schemas and unsupported forks.
Names use the common 31-character validator, so existing source names can exceed
the 27-character creation limit in `database.sh`.

Backup requires an existing database and InnoDB base tables, uses a single
transaction, includes stored objects and excludes accounts/grants/GTIDs/tablespace
administration. Publishes a complete mode-600 gzip file without overwriting.
Restore validates a private copy, requires typing the destination name, and
refuses nonempty destinations unless `--replace` is explicit. Replacement saves
a safety dump under `/var/lib/infra-scripts/backups/` before DROP/CREATE; preserves
schema defaults and database-level grants/passwords. Partial import is possible;
no automatic rollback. DEFINER/schema references remain; review compatibility.
Backup/restore share the target run record/lock. [Full transfer steps](mysql-server-transfer.md).

## https.sh

[Source](../scripts/https.sh). Root, existing enabled direct nginx site, Certbot
nginx plugin/timer and working public DNS/HTTP reachability required.

```sh
sudo ./scripts/https.sh DOMAIN EMAIL [ADDITIONAL_DOMAIN...]
```

Automatically includes all literal `server_name` domains from the primary site's
enabled config, plus any explicit additional domains. Deduplicates and validates
names; every name must be declared in an enabled config with a public port-80
listener. These textual checks support multiline name declarations but do not
resolve includes or interpret arbitrary nginx configuration. Wildcards, regex
names and variables are refused. Validates nginx, then runs noninteractive
Certbot with one `-d` per name, accepting CA terms and requesting HTTPS redirects.
Uses `--cert-name DOMAIN --expand` so adding aliases expands the named certificate
without forcing renewal on unchanged runs. See the
[Certbot certificate update documentation](https://eff-certbot.readthedocs.io/en/stable/using.html#re-creating-and-updating-existing-certificates).
Enables `certbot.timer`. No DNS/firewall changes; not for tunnel sites.

```sh
# All names already configured for this app are included automatically:
sudo ./scripts/https.sh example.com you@example.com
# Or share a certificate across two separately configured direct sites:
sudo ./scripts/https.sh example.com you@example.com admin.example.com
```

Configure nginx names first with `site.sh --alias` (same app) or a separate
`site.sh` invocation (different app). Every requested name must resolve here,
with inbound ports 80/443 reachable. Existing certificate lineages with custom
names require manual Certbot management. Prior Certbot changes remain if a later
step fails. Verify renewal with `sudo certbot renew --dry-run`.

## doctor.sh

[Source](../scripts/doctor.sh). Root, Ubuntu/systemd and installed check tools.

```sh
sudo ./scripts/doctor.sh [--docker-user USER]
```

Checks SSH defaults, UFW/IPv6, fail2ban, swap, disk, reboot marker, failed systemd
units, installed nginx/PHP/database services/modules, and standard DB-port
exposure. Optional user checks verify rootless Docker/system masks. Missing
optional software is skipped. Continues after failures with PASS/FAIL/WARN/SKIP;
most external checks have a 15-second timeout. Exit 0 healthy, 1 failures,
2 warnings only. Writes run history but performs no repairs/config changes.
No app-route test, external firewall scan, custom-port audit or backup restore test.

## status.sh

[Source](../scripts/status.sh). Root; `--json` is its only option. Reads the latest
records in `/var/lib/infra-scripts/runs` as a table or JSON array. No records means
unknown prior activity. Does not probe current services or write a run record.

```sh
sudo ./scripts/status.sh
sudo ./scripts/status.sh --json
```

## Shared helper scripts

These are implementation support files, not standalone administration commands.
Shell libraries are sourced; `common.sh` also sets strict Bash behavior. Entry
points invoke the Go CLI for shared operations and stream the PHP queue preflight to the site user's
PHP CLI. Callers supply tools, validated arguments, privileges and state as
described by each file's header.

| File | Functions and responsibilities |
| --- | --- |
| [common.sh](../scripts/common.sh) | `fail`, `require_root`, `validate_name`, `validate_domain`; enables errexit/nounset/pipefail and sources run tracking |
| [lib/packages.sh](../scripts/lib/packages.sh) | `require_ubuntu`, `refresh_packages`, `install_packages`; candidate preflight, repository-error failure, 300s dpkg timeout, retries, preserve existing config |
| [lib/composer.sh](../scripts/lib/composer.sh) | `install_composer PHP_BINARY [DESTINATION]`; downloads/checks SHA-384, validates without project plugins/scripts, installs compatible upstream Composer; isolated temp cleanup |
| [lib/php-repository.sh](../scripts/lib/php-repository.sh) | Signed Sury source setup, legacy PPA migration and APT index verification |
| [lib/php.sh](../scripts/lib/php.sh) | PPA detection, package availability/bundle mapping, module normalization, deployment extension baseline and strict/non-strict report |
| [lib/nginx.sh](../scripts/lib/nginx.sh) | Key/candidate verification, module guard, fresh www-data nginx configuration generation |
| [lib/nginx-sites.sh](../scripts/lib/nginx-sites.sh) | Domain validation/deduplication, declared-name discovery, alias conflict checks and single-line name updates |
| [github.go](../tui/internal/tools/github.go) | GitHub remote validation, deploy key reuse and native per-user SSH config management |
| [lib/laravel-worker-preflight.php](../scripts/lib/laravel-worker-preflight.php) | Bootstraps Laravel as the site user; checks async queue driver, PHP extensions and retry/visibility timing before worker setup |
| [tools.go](../tui/internal/tools/tools.go) | Brotli module build arguments, managed performance includes, conservative static cache rules and site layout validation |
| [migration.go](../tui/internal/tools/migration.go) | Private Laravel bundle integrity/archive validation, source metadata, dotenv merge and maintenance file generation |
| [lib/mysql.sh](../scripts/lib/mysql.sh) | MySQL key/candidate verification and existing-server version/fork guards |
| [lib/doctor.sh](../scripts/lib/doctor.sh) | `doctor_report` updates caller's finding counters; `doctor_check` runs bounded checks and continues |
| [lib/runs.sh](../scripts/lib/runs.sh) | JSON escaping/selected field reads, atomic record replacement, per-target locking, code fingerprint, cleanup/final-result and signal traps |
| [lib/provision/packages.sh](../scripts/lib/provision/packages.sh) | `install_provision_packages SECURITY_UPDATES`; base tools and optional unattended-upgrades |
| [lib/provision/swap.sh](../scripts/lib/provision/swap.sh) | `swap_target_mib RAM_KIB`, `setup_swap`; target sizing, existing-swap guards, persistent safe allocation |
| [lib/provision/user.sh](../scripts/lib/provision/user.sh) | `fetch_github_keys`, `setup_login_user`; key validation/merge, account/password/sudo; shared key count |
| [lib/provision/ssh.sh](../scripts/lib/provision/ssh.sh) | `discover_ssh_ports`, `harden_ssh`, `restore_ssh`; shared ports/recovery flag, socket checks, managed policy and validation/reload recovery |
| [lib/provision/firewall.sh](../scripts/lib/provision/firewall.sh) | `setup_firewall`, `setup_fail2ban`, `wait_for_fail2ban`; preserves rules and waits for jail readiness |
| [lib/provision/updates.sh](../scripts/lib/provision/updates.sh) | `setup_security_updates WORK_DIR`; daily update policy/timers without automatic reboot; preserves origins |

Entry points using history may define `run_cleanup`; do not replace the shared
EXIT trap. Pass only selected non-secret metadata to `run_start`. Provisioning
owns operation ordering, backups, verification prompts and temporary cleanup.

## Test scripts

Run tests without sudo from the repository root. The [Go integration tests](../tui/integration)
build their own temporary CLI and exercise isolated copies of the scripts.
Use `bash tests/NAME.sh` to run one suite, or run the full set with Bash.

```bash
(cd tui && go test -count=1 ./...)
for suite in composer docker doctor installers php provision; do
  bash "tests/$suite.sh" || exit 1
done
```

The full suite uses Linux, Go 1.26, Bash, Git, Node.js, rsync, GNU tar, gzip,
flock, jq, ACL tools and OpenSSH client and server tools. Deployment tests use
a local Git repository and a loopback HTTPS server. Worker tests exercise the
Laravel preflight when PHP CLI is available. Set `PHP_TEST_BINARY` to select it.
Set `SUPERVISOR_TEST_BIN` to the directory containing `supervisord` and
`supervisorctl` to exercise real worker restarts and scoped configuration
updates with dummy processes and a private Unix socket.

| Test | Coverage |
| --- | --- |
| [tests/composer.sh](../tests/composer.sh) | Verified Composer installation and failure/cleanup paths without network |
| [tests/database.sh](../tests/database.sh) | Name limits, suffixed usernames and exact database grants using mock MySQL |
| [tests/deploy-laravel.sh](../tests/deploy-laravel.sh) | Real Git fast-forwards, environment preservation, local-change/divergence guards, deployment locks, PHP selection, optional steps and stop-on-failure behavior with mocked Composer/npm |
| [tests/docker.sh](../tests/docker.sh) | Extracted daemon-config merge, preservation/backup, loopback defaults and invalid JSON |
| [tests/docker-access.sh](../tests/docker-access.sh) | Real socket ACLs, reboot hook restoration, account/context guards and reruns with mocked Docker/systemd |
| [tests/doctor.sh](../tests/doctor.sh) | Reporting counters, failed/missing checks and continued reporting |
| [tests/installers.sh](../tests/installers.sh) | Invalid installer arguments, dashboard shortcut safety and mocked APT candidate preflight |
| [tests/laravel.sh](../tests/laravel.sh) | Interactive key gate, cloning/copying, resume and partial-stage failure behavior |
| [tests/laravel-scheduler.sh](../tests/laravel-scheduler.sh) | User crontab preservation, repeat installs, PHP updates, backups, prerequisite checks, conflicting entries and read/install failures |
| [tests/laravel-worker.sh](../tests/laravel-worker.sh) | Supervisor generation/parser, group-scoped updates, backups, rejected config recovery, failed startup, installer orchestration and effective Laravel retry/visibility checks |
| [tests/github-deploy.sh](../tests/github-deploy.sh) | Key reuse, native OpenSSH host selection, config preservation, idempotency and Git remote migration |
| [tests/migrate-laravel.sh](../tests/migrate-laravel.sh) | Real bundle/file round trip with mocked administration, environment/key preservation, unsafe archives, corrupt data, collisions and offline failure behavior |
| [tests/mysql-backup.sh](../tests/mysql-backup.sh) | Export/import errors, real gzip corruption checks, confirmation, replacement safety dump and private auth |
| [tests/mysql.sh](../tests/mysql.sh) | Fresh/upgrade installer flow, backup ordering/errors, auth/version guards, keys and candidates |
| [tests/nodejs.sh](../tests/nodejs.sh) | Latest stable resolution, Ubuntu upgrade/reruns, repository lag/origin, download errors and installed-version verification |
| [tests/nginx.sh](../tests/nginx.sh) | Fresh/existing installs, backup preservation, incompatible config/modules, keys/candidates and validation failures |
| [tests/web-performance.sh](../tests/web-performance.sh) | Cache boundaries, real configuration rendering, repeat runs and validation/reload rollback |
| [tests/php-repository.sh](../tests/php-repository.sh) | PHP source migration, mixed files, index validation and reruns |
| [tests/php.sh](../tests/php.sh) | Enabled/disabled PPA sources, bundle resolution, module normalization, arguments and strict/non-strict reporting |
| [tests/provision.sh](../tests/provision.sh) | Input rejection, swap sizing, generated SSH policy through real OpenSSH parser, mocked fail2ban readiness |
| [tests/runs.sh](../tests/runs.sh) | History lifecycle, errors/cleanup/signals, locks, permissions, fingerprints, JSON/status and entry-point integration |
| [tests/sites.sh](../tests/sites.sh) | Site creation with aliases, installed-site updates/rollback, HTTPS name coverage, argument validation and certificate failures |

These checks do not replace live Ubuntu installation, reboot/SSH reconnection,
rootless networking/firewall testing from another machine, or a real database
upgrade/restore rehearsal. Earlier threads record a provision assertion failure
also reproduced on their unchanged baseline; historical test claims are not
claims that all suites passed on every host.

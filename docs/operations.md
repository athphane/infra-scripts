# Check runs, troubleshoot failures, and maintain sites

Examples assume the whole repository at `~/infra-scripts` on the server. Use your
normal administrator and sudo. These commands inspect existing state; repairs
require understanding the reported configuration before changing it.

For checks across machines, see [workstation setup and troubleshooting](workstation.md). Server run history stays on each host.

## Run history and checkpoints

```sh
cd ~/infra-scripts
sudo ./scripts/status.sh
sudo ./scripts/status.sh --json
sudo cat /var/lib/infra-scripts/runs/provision.json
```

Run summaries belong to the server under `/var/lib/infra-scripts/runs/`, rather
than root's or an administrator's `.config`. Directories are root-owned mode 700;
JSON and stable lock files are mode 600. Include this state in server backups.
`INFRA_STATE_DIR` explicitly relocates state for readers and writers; keep it
consistent. Laravel checkpoints and restore safety backups follow the same base.

There is one latest record per script/target, not an append-only audit log:

| Record | Target |
| --- | --- |
| `provision.json` | This server's provisioning attempt |
| `install-nginx.json`, `install-mysql.json` | Component installation on this server |
| `install-php-8.4.json`, `install-python-3.12.json` | Selected runtime version |
| `install-docker-admin.json` | Rootless Docker for a particular account |
| `setup-web.json`, `setup-mysql.json`, `setup-docker.json` | Legacy setup mode |
| `site-example.com.json`, `https-example.com.json` | Individual site/certificate command |
| `database-example_com.json` | Application database creation |
| `laravel-example.com.json` | Laravel bootstrap attempt |
| `install-supervisor.json` | Supervisor installation |
| `laravel-worker-example_com-default.json` | Supervisor worker setup for a site user/group |
| `mysql-backup-example_com.json` | Latest backup or restore for that database |
| `doctor.json` | Latest health report |

Each record contains schema version, script, target, selected non-secret options,
SHA-256 of entry point plus shared helpers, UTC start/finish, result, exit code
and last successful completion. Failed reruns preserve the earlier success time.
Passwords, raw command lines, environment files and Certbot email are excluded.

Results are `running`, `succeeded`, `failed`; doctor also uses `warnings` for exit 2.
SIGINT/SIGTERM normally finalize failure (130/143). Power loss, SIGKILL or a final
write failure can leave `running`; it does not prove a process is still executing.
An initial history-write failure prevents operational work. A final write failure
makes an otherwise successful command fail, retaining completed server changes.

History prints before reruns but never skips work. It is not live health or a
provisioning resume mechanism. Missing records mean unknown, including pre-tracking
runs. Same-script/target locks prevent overlap, not conflicts across commands.
Do not delete stable lock files to bypass an active run.

Laravel alone additionally has resumable stages under
`/var/lib/infra-scripts/laravel/DOMAIN/`. Those checkpoints differ from JSON
summaries. See [deployment](laravel-deployment.md) before retrying partial stages.

## Live health

```sh
sudo ./scripts/doctor.sh
sudo ./scripts/doctor.sh --docker-user admin
```

Doctor checks local SSH defaults, firewall/fail2ban, swap, disk/reboot/failed units,
nginx/PHP/databases and standard database listener ports. Optional components are
skipped when absent. It continues after findings and writes only its run summary;
it does not repair configuration. Exit 0 means no findings, 1 failures, 2 warnings
only. Missing PHP modules, low swap, disk >=90%, pending reboot and unexpected
standard DB listeners are warnings. Authentication customizations, missing tools
and timeouts can also cause failed checks.

Inspect the actual service logs/settings to resolve failures. This is not an
external firewall test, per-app HTTP test, backup restoration check, complete SSH
Match-policy audit or custom database-port scan.

## PHP repository and Composer

The [old Ubuntu PHP PPA](https://launchpad.net/~ondrej/+archive/ubuntu/php)
is frozen. Fresh installs use the [Sury PHP repository](https://packages.sury.org/php/README.txt).
On an existing server where APT reports the label change to
`PPA for PHP (deprecated)`, pull the updated checkout and run the repository
setup before retrying the command that failed.

```sh
sudo ./scripts/setup-php-repository.sh
apt-cache policy php8.4-fpm
```

Check for `https://packages.sury.org/php` under the candidate version. Substitute
your installed PHP version. This command only sets up package sources and
prerequisites. Use `install-php.sh` separately to install PHP or refresh Composer.

On Jammy and Noble the migration allows the label change only for files
dedicated to the old PHP PPA. It installs the maintainer's
`debsuryorg-repository-php` package if needed, verifies the new package index,
then moves the old files to a uniquely named backup under `/root/php-ppa-backup.*`.
If the PPA shares a file with another source, separate its entry into a dedicated
file in `/etc/apt/sources.list.d/` first. Preserve the original signing key settings.
A rerun reuses the enabled Sury source.

Fresh setup uses a repository-specific `Signed-By` keyring. A changed bootstrap
package checksum stops installation. Review the upstream keyring release and
update the pinned hash in [the repository helper](../scripts/lib/php-repository.sh)
before retrying. Dpkg lock waits are up to five minutes. Retry APT index updates
after the lock owner finishes.

Composer deprecations under PHP 8.4 came from Ubuntu's older `/usr/bin/composer`
libraries, while FPM validation itself succeeded. Both current PHP install paths
use SHA-384-verified upstream Composer at `/usr/local/bin/composer`. Reruns refresh
the compatible release; the distro copy remains. Check PATH if warnings persist:

```sh
command -v composer
/usr/local/bin/composer --version
```

Run application Composer commands as the site's user. The installer suppresses
root warnings only for its isolated binary-version check, without project plugins.
Missing extensions are nonfatal by default and reported for CLI/FPM; use
`--require-all` for strict completeness. Existing disabled modules need review.

## NGINX upgrades

The updated installer configures nginx.org stable and upgrades to its selected
candidate when rerun. It backs up config/repository files, preserves the expected
www-data/sites-enabled layout, checks key/package origin, validates and restarts.
It refuses dynamic module packages or unsupported layouts for manual review.
Do not blindly rerun the incomplete key/repository commands from the old pasted
guide. A distro's upstream version number alone does not show whether backported
security fixes are present. No exact future stable version is promised here.

```sh
sudo ./scripts/install-nginx.sh
sudo nginx -t
nginx -v
```

This is not a full system upgrade or automatic rollback. Package scripts can
restart nginx during installation. Keep `/root/nginx-config.*` backups and plan
for interruption. Vendor sources are not automatically included in unattended
update origins.

## Site configuration, ownership and logs

| Purpose | Path / action |
| --- | --- |
| nginx site | `/etc/nginx/sites-available/DOMAIN`, enabled by symlink |
| PHP pool | `/etc/php/VERSION/fpm/pool.d/infra-USER.conf` |
| PHP socket | `/run/php/infra-USER.sock` |
| App/public files | `/srv/www/DOMAIN` and `/srv/www/DOMAIN/public` |
| nginx logs | `/var/log/nginx/DOMAIN.access.log`, `DOMAIN.error.log` |
| Site PHP errors | `/srv/www/DOMAIN/logs/php-error.log` |
| DB credentials | `/root/database-NAME.txt` |

After manually editing nginx: `sudo nginx -t`, then
`sudo systemctl reload nginx`. After PHP pool edits:
`sudo php-fpm8.4 -t`, then `sudo systemctl reload php8.4-fpm` (use your version).
Configure log rotation for custom PHP logs yourself. Site scripts are
creation-only; use direct edits for changes, not another creation command.

Disable a site by removing only its enabled nginx symlink, validating, then
reloading. Users, pools, directories and databases remain for explicit manual
cleanup. Failures during creation can leave those objects too; inspect before
retrying. There is no general rollback/reconciliation loop.

For Laravel writes/uploads, deploy as the site user. www-data is added to the
site user's group; public files need group read/traverse. PHP owns its storage
and cache writes. See [deployment permissions](laravel-deployment.md#5-verify-ownership-and-uploads).

## SSH bans, network names and IPv6

For tunnel sites, route the public hostname to `http://127.0.0.1:8080` and set
the connector's HTTP Host Header to that hostname. Enforce HTTPS at the edge;
the generated config reports HTTPS to PHP/upstreams. Client-IP restoration is
not configured, so nginx logs the connector address. Direct sites log their
connecting peer. Configure real-IP trust separately if needed.

A rule such as `REJECT IN ... # by Fail2Ban after 5 attempts against sshd` means
failed SSH attempts triggered a ban, not that a successful login occurred.
Network ownership does not identify the person behind traffic. Inspect locally,
replacing the documentation address `203.0.113.10` with the address in your logs:

```sh
sudo fail2ban-client status sshd
sudo journalctl -u ssh --since '24 hours ago' | grep -F '203.0.113.10'
```

Provisioning does not rename the interface to `eth0`, change Netplan/udev/boot
naming policy, or disable IPv6. Earlier advice was to diagnose whether failures
were broken outbound routing, bad AAAA records or container networking, rather
than disable IPv6 globally by default. No concrete failure diagnosis or disable
change was completed in that thread. UFW IPv6 protection is required by these
scripts even if you only publish IPv4 sites. Generated direct nginx sites have
no explicit IPv6 listener; configure/test one before publishing AAAA records.

## Repository access and unsigned commits

If you host the repository on Gitea and keep GitHub as a secondary remote, the
configuration might look like this (replace the example hosts and owner):

```text
origin  git@git-ssh.example.com:example-org/infra-scripts.git
github  git@github.com:example-org/infra-scripts.git
```

Inspect your own checkout with `git remote -v` before pulling/pushing. Remote
settings do not establish remote availability or current repository privacy.
Private GitHub clones use read-only per-repository keys; see [access setup](new-server.md#2-optional-clone-the-private-repository).

The Gitea thread found that the proxied web hostname did not accept direct SSH
on port 22. It used a separate Cloudflare Access SSH hostname through cloudflared;
the SSH hostname and cloudflared executable path needed correcting. After the
public key was authorized in Gitea, the push succeeded. A
working web hostname alone does not establish an SSH transport configuration.

Repeated commit requests hit a GPG dialog timeout. The requested unsigned commits
were completed using signing disabled for that operation; the Gitea thread also
reported disabling signing repository-locally. To request one unsigned commit
without changing global settings, use `git -c commit.gpgsign=false commit ...`.
No push or signing change is part of this documentation update.

## Work still outside these scripts

Cloud provisioning/DNS/firewalls, tunnel connectors, Horizon/custom workers,
release deployment, backup scheduling/retention/off-server storage and restore
rehearsals remain separate. The current MySQL transfer helper covers a manual
application-database backup/restore workflow, not a complete server backup system.
Production PHP tuning, Xdebug policy and third-party update-origin selection also
need separate configuration. Full Ubuntu VM testing, reboot/reconnection and
external rootless/UFW behavior remain validation gaps recorded by the project.

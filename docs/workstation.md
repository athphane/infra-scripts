# Infra CLI usage guide

[Download the PDF](workstation.pdf) · [Script reference](scripts.md) · [Documentation index](README.md)

Manage Ubuntu servers over SSH from a Linux workstation. Run **`infra`**
as your regular workstation user to choose a server. Run **`sudo infra`**
on an Ubuntu server to manage that machine directly.

| Your starting point | Where to begin |
| --- | --- |
| A server already runs the dashboard | [Set up the workstation](#set-up-the-workstation), then [register the server](#register-and-open-a-server). |
| An existing server needs the dashboard | [Install the server shortcut](#prepare-each-ubuntu-server), then register it. |
| A fresh Ubuntu VPS | [Set up the workstation](#set-up-the-workstation), then [provision the VPS](#provision-a-fresh-ubuntu-vps). Provisioning registers it for you. |

### In this guide

- [Dashboard shortcuts](#live-dashboard), [setup](#connect-your-workstation) and [server registry](#register-and-open-a-server)
- [Server dashboard](#read-the-server-dashboard) and [site inspection](#inspect-a-site)
- [Combined reports](#check-several-servers), [site lookup](#locate-a-site-across-servers) and [worker, scheduler and service checks](#inspect-workers-schedules-and-services)
- [Remote actions](#run-one-remote-action) and [a Laravel deployment walkthrough](#deploy-and-verify-a-laravel-site)
- [Configuration drift](#fleet-maintenance) and [dashboard updates](#update-dashboard-checkouts)
- [Fresh VPS provisioning](#provision-a-fresh-ubuntu-vps) and [recovery](#resume-after-an-interruption)
- [Troubleshooting](#troubleshooting) and [command reference](#command-reference)

The workstation saves SSH destinations and fetches reports on demand.
Configuration and run history stay on each server. Servers continue working
when the workstation is off. No extra listening port or central database is required.

> Screenshots show the Go CLI running with simulated server data. Replace
> the sample hosts, domains, users and groups before running commands.

## Live dashboard

On Linux AMD64, [download the binary](#download-the-linux-amd64-binary)
or build it from the checkout root with Go 1.26 or later. Keep the binary
and scripts at the same revision.
The Ubuntu installer builds it on the server. Existing server registries
and older servers that provide the inventory JSON format still work.

```sh
(cd tui && go build -o infra-tui .)
./scripts/infra.sh
```

| Key | Action |
| --- | --- |
| ↑ / ↓ or j / k | Move through servers or sites |
| a | Register a server from your workstation |
| Enter | Fetch the selected server's inventory or show site details |
| / | Filter by server name, group, SSH destination, domain or alias. Press Enter to apply. |
| PgUp / PgDn | Scroll through the selected site’s details |
| o | Connect to the server interactively, or open the selected site's action menu when running locally as root |
| g | Open the actions menu for fleet reports or local administration |
| r | Refresh immediately |
| Esc | Clear a filter, return to the previous view or exit |
| q | Quit the dashboard |

Opening the registry makes no SSH connections. The selected server refreshes
every 15 seconds while its inventory is open. A failed check pauses refresh
and marks any previous data as stale. Press **r** to retry. If batch SSH or
noninteractive sudo is unavailable, press **o** to connect interactively.

Use `infra servers --json` to read the same registry and
`infra inventory --server web-01 --json` to request a snapshot. The dashboard
and remote inventory command run `sudo -n /usr/local/bin/infra inventory --json`
over SSH. On a server use `sudo infra inventory --json` directly.

## Connect your workstation

### Set up the workstation

For the server registry and SSH reports, you can install the
[downloaded binary](#download-the-linux-amd64-binary) as `~/.local/bin/infra`
with mode 0755. Run it without sudo and install the OpenSSH client.
For VPS provisioning, use a full Git checkout. The source build below
also requires Go 1.26 or later.

From the repository root, check your tools and any existing shortcut.
Git is required for onboarding. Install missing tools with your distribution's
package manager. Run the server installer only on Ubuntu servers.

```sh
go version
ssh -V
(cd tui && go build -o infra-tui .)
git --version
command -v infra
./scripts/infra.sh --help
```

If you need a shortcut and `~/.local/bin` is on your PATH, run these commands
once. Keep the checkout in place. You can also substitute `./scripts/infra.sh`
for `infra` throughout this guide.

```sh
mkdir -p ~/.local/bin
ln -s "$PWD/scripts/infra.sh" ~/.local/bin/infra
```

Use your usual SSH configuration for the account, port and identity. For
example, an entry in `~/.ssh/config` might look like this.

```sshconfig
Host web-a
    HostName web.example.com
    User admin
    Port 22
```

Connect with `ssh web-a` and verify the host key against a trusted fingerprint
before accepting it. Exit back to the workstation. Repeat for each destination.
The dashboard requires a known host key.

### Download the Linux AMD64 binary

1. On the server, check that `uname -m` prints `x86_64`. For ARM64,
   [build from source](#prepare-each-ubuntu-server).
2. Sign in to GitHub with repository read access. Open **Actions → Build
   infra-tui** and select a successful push to **main** for the commit you
   trust. Under **Artifacts**, download **infra-tui-linux-amd64**. Save the
   SHA-256 from the workflow run summary.
3. From your download directory, copy the file to the administrator account.
   Replace `web-a` with your verified SSH destination.

```sh
scp infra-tui-linux-amd64 web-a:~/
ssh web-a
cd ~
sha256sum infra-tui-linux-amd64
```

Compare the hash with the workflow summary before installing. Stop if they differ.
The artifact is a single executable. No extraction or Go installation is
needed. Choose **one** installation below. The `install` command sets the
executable bit. For a one-off run, use `chmod +x ~/infra-tui-linux-amd64`
and `sudo ~/infra-tui-linux-amd64 inventory --json`.

#### Standalone dashboard and reports

On Ubuntu with sudo, check `ls -l /usr/local/bin/infra` first. If it already
links to `scripts/infra.sh`, keep the link and use the checkout instructions
below. These commands install or replace a standalone binary.

```sh
sudo install -o root -g root -m 0755 ~/infra-tui-linux-amd64 /usr/local/bin/infra
sudo /usr/local/bin/infra inventory --json
sudo /usr/local/bin/infra monitor
sudo /usr/local/bin/infra
```

Press **q** to exit. Repeat the download, verification and installation to
upgrade. Keep the binary and its parent directories protected from untrusted
writes. For unattended SSH reports, [check the exact sudo permissions](#check-several-servers).

The dashboard, inventory, sites, workers, schedules, services and monitoring
reports run without a checkout. They read the host's existing configuration.
Service status needs running systemd and `systemctl`. Worker status uses
Supervisor, and Laravel task details depend on the site's PHP and Artisan.
An empty server can show no managed sites. Installing the binary does not
provision services or create monitoring history.

#### Full management with the downloaded binary

Site creation, HTTPS, database setup, deployments and other script-backed
actions need the matching `scripts/` directory. Use a trusted administrator
checkout on the server. Compare `git rev-parse HEAD` with the workflow run's
commit and check for local edits before installing. Keep the checkout and
its parent directories protected from untrusted writes.

```sh
cd ~/infra-scripts
git status --short
git rev-parse HEAD
```

Once the clean checkout matches, install as the checkout owner. Skip the
link command if it already points to this launcher. If switching from
standalone, move the old standalone file aside before creating the link.

```sh
install -m 0755 ~/infra-tui-linux-amd64 tui/infra-tui
./scripts/infra.sh --help
sudo ln -s "$PWD/scripts/infra.sh" /usr/local/bin/infra
sudo /usr/local/bin/infra inventory --json
```

Keep the checkout in place. After a manual pull, install the matching
download again. Fleet `versions` and `update` require the launcher and a clean Git
checkout on `main` with access to `origin`. Applying fleet updates also
requires Go on the server to build the incoming revision.

### Prepare each Ubuntu server

For a source build, run the [Ubuntu installer](scripts.md#install-infrash)
from a trusted permanent checkout. Alternatively, use the
[prebuilt executable](#download-the-linux-amd64-binary) above.

```sh
sudo ./scripts/install-infra.sh
sudo infra
```

Confirm the expected sites appear, then press **q**. The installer links
`/usr/local/bin/infra` into the checkout. Registering a server does not copy
or update scripts.

## Register and open a server

```sh
infra servers add web-01 web-a --group production
infra servers add web-02 web-b --group production
infra servers add staging-01 admin@staging.example.com --group staging
infra servers
infra
```

`web-01` is the **local name** and `web-a` is the **SSH destination**.
Registration saves the entry without connecting.

![Server picker with web-01 selected from three registered servers](../assets/infra-servers.png)

Select a row and press **Enter** to inspect it. Press **o** or run
`infra remote web-01` to connect over SSH and run `sudo /usr/local/bin/infra`.
Enter your sudo password on the server if prompted. Press **q** to return.

Press **a** to add a server. **Enter** advances and saves on the final field.
**Shift+Tab** goes back and **Esc** cancels. The group defaults to `default`.

![Registering web-03 with SSH alias web-c and group production](../assets/infra-add.png)

### Change or remove an entry

The registry is `~/.config/infra/servers.json` or
`$XDG_CONFIG_HOME/infra/servers.json` (mode 600). Keep credentials in SSH.

Names and groups allow up to 63 ASCII letters, digits, underscores, dots or
hyphens. Start with a letter, digit or underscore. Names must be unique.
To change a group or destination, remove and re-add the local entry.
This leaves the server and SSH configuration untouched.

```sh
infra servers remove staging-01
infra servers add staging-01 staging-b --group staging
```

## Read the server dashboard

In the workstation picker, select `web-01` and press **Enter**. The header
shows the registered name and the time of the last successful snapshot.
Press **r** to refresh. Select a site and press **Enter** again for details.

For management actions, press **o** to connect, or run `infra remote web-01`.
If already logged in to the server, run `sudo infra`. Check the hostname in
the header before opening the site menu.

![Read-only snapshot of web-01 showing CPU, RAM, disk, six active services and two sites](../assets/infra-dashboard.png)

### Interpret a snapshot

- **CPU, RAM and disk** describe the server as a whole. Disk covers the
  root filesystem. If the terminal has fewer than 18 rows or 72 columns,
  the dashboard shows percentages in place of the meters. Run
  `sudo infra services` for the one-minute load average.
- **Services** lists selected loaded systemd units. An open circle marks
  a unit outside the active state. Investigate its reported state.
- **Sites** come from enabled nginx configurations recognized by the scripts.
  A custom layout may be missing. On narrow terminals, open a row to see
  fields that do not fit.
- **Workers** shows running processes against configured processes. In this
  example, open `api.example.com` to investigate the missing process.
- **g → Monitoring report** opens backup and configuration checks. **Server diagnostics**
  runs a health check after confirmation and records the result.

## Inspect a site

Press **Enter** on a site to see the full scheduler status, certificate,
owner, runtime and queue groups. In this example the backend is listening,
but only one of the two `mail` workers is running. Use **↑** and **↓** to
compare sites without leaving the detail view.

![Details for api.example.com showing its Laravel runtime, scheduler and mail worker count](../assets/infra-site.png)

### Investigate a failed request

On the server, highlight the site and press **o** to open its actions.
From a workstation snapshot, **o** first connects to the server. Select the
site there and press **o** again.

1. Open **Nginx access log** to locate the request and response code.
2. Compare **Nginx error log** with the PHP or Laravel log around that time.
3. For background work, open **Site and worker details**, then choose the
   worker log and process. Inspect **Failed queue jobs** for retained failures.
4. If a scheduled operation is missing, compare **Scheduled tasks** with
   **Scheduler history**. A successful scheduler exit does not establish that
   a specific task completed.

Log views show recent excerpts. Logs and task arguments may contain secrets.
Scheduled task and failed job listings boot Laravel as the site user. Use
them only on trusted applications.

## Check several servers

In the workstation picker, press **g** to open the fleet menu. Choose
**All workers** to compare queue groups, or **All sites** to locate a domain.
Press **q** to close the report.

![Fleet menu with All workers selected and options for reports, drift and updates](../assets/infra-fleet.png)

Interactive management accepts SSH and sudo prompts. Combined reports
run unattended. Choose the permission needed for each report.

| Workstation command | Scope | Command run on each server |
| --- | --- | --- |
| `infra overview` | All registered servers, also available as **All sites** | `sudo -n /usr/local/bin/infra inventory --json` |
| `infra find www.example.com` | Exact domain or alias across registered servers | `sudo -n /usr/local/bin/infra inventory --json` |
| **Fleet monitoring** | All registered servers | `sudo -n /usr/local/bin/infra monitor` |
| `infra fleet web-a web-b` | Explicit SSH destinations, independent of the registry | `sudo -n /usr/local/bin/infra monitor` |

Test each required report from the workstation using the SSH destination.

```sh
ssh -nT -oBatchMode=yes -oStrictHostKeyChecking=yes web-a \
  'sudo -n /usr/local/bin/infra inventory --json'
ssh -nT -oBatchMode=yes -oStrictHostKeyChecking=yes web-a \
  'sudo -n /usr/local/bin/infra monitor'
```

If you grant passwordless sudo, limit it to the exact reporting commands
needed by the account. Keep the entire linked checkout protected from writes
by users who should only read reports. You can skip unattended reporting and
continue using the interactive dashboard.

### Check access before relying on a report

A successful SSH login confirms access to the account. Each unattended check
also requires its own sudo permission. If the inventory check returns JSON
but monitoring fails, you can still use **All sites** and the worker reports.
Use the interactive dashboard for monitoring while the permission is reviewed.

## Locate a site across servers

Press **g** and choose **All sites** for a snapshot of every registered server. Use
`infra find` for an exact primary domain or alias. If several environments
use the same name, narrow the query to the intended group.

```sh
infra overview
infra overview --group production
infra find www.example.com --group production
```

![Example inventory grouped by server, including a worker count mismatch on api.example.com](../assets/infra-overview.png)

### Follow up on an unexpected result

In the example, `api.example.com` runs on `web-01`. The `! 1/2` marker
means only one of two configured worker processes is running. A listening backend does not prove
the site responds over HTTP. Scheduler status describes cron configuration
and service state. Check [monitoring](scripts.md#monitoring) for scheduler
exit history, backup ages and configuration changes.

Reports check up to five hosts concurrently with a 30-second limit per host.
A failed host leaves other results visible and makes the CLI exit nonzero.
A lookup with no match also exits nonzero. If a server failed, a missing
result cannot rule out a site on that server. A successful report may still
contain warnings.

## Inspect workers, schedules and services

In the picker, press **g** and choose **All workers**, **All schedules** or **All services**.
Each view requests the same inventory JSON as **All sites**. No additional
sudo permissions are required. Use one of the following scopes on the
workstation. Without a scope these commands inspect the local server with sudo.

```sh
infra sites --all
infra workers --all
infra workers www.example.com --group production
infra schedules --group production
infra schedules example.com --all
infra services --all
```

- `sites --all` is equivalent to `overview`. Use `--group NAME` in place of
  `--all` to query only that group.
- Workers include managed Supervisor groups, queue connections, running and
  expected process counts, and process status lines. A question mark means
  the running count was unavailable.
- Schedules show Laravel sites, cron status and whether exit history is
  configured. Check the server version before relying on the history flag.
- Services list the selected systemd units and their states per server,
  including servers without sites.

Worker and schedule reports accept an optional exact domain or alias.
A scoped schedule lookup reads the snapshot without starting Laravel.
For individual tasks, open the server dashboard and select **Scheduled tasks**.

### Recover a stopped worker group

Suppose the report shows a stopped process in the `mail` group on `api.example.com`. Check its
log and determine whether restarting is appropriate. A restart affects all
processes in that group. Allow time for active jobs to finish.

```sh
infra workers api.example.com --group production
infra remote web-01 worker-restart api.example.com mail
infra workers api.example.com --group production
```

![Confirmation for restarting the mail worker group, with Cancel selected](../assets/infra-confirm.png)

Check the server, site and exact Supervisor group. Select **Confirm and run**
only when ready. Confirm that the running count recovers and remains stable.

## Run one remote action

Use `infra remote NAME ACTION` to go straight to a single operation. The
workstation and server both need a version that supports these commands.
Check `infra remote --help` locally and `/usr/local/bin/infra manage --help`
on the server. If the server lacks `manage`, use `infra remote NAME` for its
dashboard until the server checkout has been updated.

Choose one command at a time. Each example targets the registered server
`web-01`. Replace the domain and worker group with values from its inventory.

| Command | What happens after selection |
| --- | --- |
| `infra remote web-01 doctor` | Run diagnostics and record the result. |
| `infra remote web-01 create-site` | Prompt for domain, type, account or label, exposure, runtime or upstream when applicable, and aliases. |
| `infra remote web-01 create-database` | Ask for a new MySQL database name. The [database script](databases.md) saves credentials on the server under `/root/database-NAME.txt`. |
| `infra remote web-01 https example.com` | Ask for the certificate email and include configured aliases on a direct site. |
| `infra remote web-01 deploy example.com` | Choose the branch, migrations and queue or Horizon restart options. Run as the site owner. |
| `infra remote web-01 switch-php example.com` | Choose an installed PHP version and health check path. [Review the switch procedure](scripts.md#switch-phpsh). |
| `infra remote web-01 scheduler example.com` | Install or update the managed Laravel cron entry and enable exit history. |
| `infra remote web-01 worker-add example.com` | Prompt for a new worker group, connection, queues, process count and visibility timeout. |
| `infra remote web-01 worker-start example.com mail` | Start every process in the managed mail group. |
| `infra remote web-01 worker-stop example.com mail` | Stop that group without changing autostart. |
| `infra remote web-01 worker-restart example.com mail` | Restart that group. Supervisor may wait for active jobs. |

These commands use an interactive SSH terminal, remote sudo and the installed CLI.
The server resolves a domain or alias against its current inventory and
requires exactly one matching site. Check the hostname, primary domain,
account and command in the preview. **Cancel** is selected by default.
There is no bulk execution or unattended confirmation option. Keep
passwordless reporting permissions separate from management access.

The command returns the remote operation's exit status. Cancellation at
the action prompt exits with 130. Diagnostics use 2 for warnings. If the
connection drops or a command fails, inspect the server before retrying.
Some changes may already have taken effect.

## Deploy and verify a Laravel site

### Before deployment

1. Locate the primary site with `infra find example.com`. If reports are
   unavailable, inspect it through `infra remote web-01`.
2. Verify the directory, owner, PHP version and branch. The checkout must
   already exist. Confirm the site owner can pull from origin and use
   Composer, Node and npm. Check the [deployment prerequisites](laravel-deployment.md).
3. Review pending changes and migrations. Arrange a recovery point before
   making database changes. Deployment has no automatic rollback.

### Run the deployment

```sh
infra remote web-01 deploy example.com
```

Enter the existing deployment branch. Leave migrations off to skip them.
Choose **No restart**, **Restart queues** or **Terminate Horizon** according
to the application's queue setup. Check the target and owner in the preview.
If the command is correct, select **Confirm and run**.

The deployment runs as the site owner, updates the live checkout, installs
dependencies and builds assets. Configured deployment webhooks can fire.
Watch the streamed output and keep the SSH session open.

### Verify the result

```sh
infra find example.com
infra workers example.com --group production
infra schedules example.com --group production
```

Request a known application endpoint and check the expected response.
Review application and worker logs. For a failed deployment or lost SSH
connection, inspect the live revision and migration state before retrying.
The inventory alone cannot tell you which application commit is serving.

> **Dashboard updates are separate.** `infra update` changes the server's
> infrastructure scripts. Use `deploy` for the Laravel application.

## Fleet maintenance

### Check versions and configuration drift

Press **g** and choose **Script versions** or **Configuration drift** in the picker, or use
the commands below. Both reports default to all registered servers. Select
one with `--server NAME` or a group with `--group NAME`.

```sh
infra versions
infra versions --server web-01
infra drift --group production
```

**Versions** resolves each server's installed `/usr/local/bin/infra` shortcut
and compares the checkout's HEAD with the current main branch on its own
Git origin. Different servers can have different origins. A different
commit indicates a mismatch. Fast-forward eligibility is checked during
the update. The workstation's checkout is never copied to a server.

**Drift** uses the existing monitor permission. It shows paths added,
removed or changed since each server's last saved baseline. This includes
enabled nginx sites, managed PHP pools, Supervisor groups and tracked
crontabs. Open that server's dashboard and choose **g → Save
baseline** after reviewing its configuration. See [baseline coverage and
limitations](scripts.md#monitoring). The report never accepts changes.
Missing baselines and failed checks produce a nonzero exit. A successful
comparison can still report changes.

### Review a change before accepting it

1. Open `infra remote web-01` and choose **g → Monitoring report**.
   Review tracked scheduler exits, backup ages and configuration paths.
2. Compare each changed file with the intended server configuration.
   Investigate unexpected edits before replacing the baseline.
3. Choose **g → Save baseline**. Review the comparison, close the
   pager and confirm the replacement. Run `infra drift --server web-01` again.

A baseline records hashes, not restorable file contents. Keep separate backups.
Missing backup records mean the dashboard cannot establish the backup age.

## Update dashboard checkouts

Use a trusted SSH account that owns the checkout and its Git directory.
Each server needs a clean main branch, an installed shortcut pointing to
the tracked `scripts/infra.sh`, and noninteractive access to its trusted
origin using the owner's usual Git and SSH configuration. Version checks
and updates run as the login account without sudo. Older installed dashboards
can be updated this way because the workstation runs the Git checks over SSH.

Start with a preview and update a single server before selecting a group.

```sh
infra update --all --dry-run
infra update --server web-01
infra versions --server web-01
infra update --group production
```

Choose exactly one scope. In the picker, **g → Update dashboards** offers a group
or all servers. The preview queries up to five hosts concurrently, shows
the installed and proposed revisions and skips current checkouts. If any
preview fails, no updates start. Review the targets and revisions before
selecting **Confirm and run**. Close the preview with **q** first when using the fleet menu. **Cancel** is
the default. A dry run never fetches objects or writes the checkout.

![Dashboard update preview with one pending revision and Cancel selected](../assets/infra-update.png)

After confirmation, updates run one SSH destination at a time. Each server
rechecks the checkout, fetches main, checks the approved revision, refuses
divergent history and builds the proposed Go binary before a fast-forward.
The checkout owner needs Go with automatic toolchain selection or Go 1.26+
and access to the required modules. A failed build leaves the old checkout
in place. The updater verifies HEAD and replaces the binary after merging. The first failure
stops the remaining updates. Earlier successes stay in place. After a
timeout or disconnect, verify the affected server before retrying. No
application deployments, package upgrades, service restarts or baseline
changes are requested by the updater.

## Provision a fresh Ubuntu VPS

Use this workflow for a **new machine**. For a server that already has a
dashboard, skip to [registration](#register-and-open-a-server). The command
creates the administrator, runs [host provisioning](new-server.md) and
installs the dashboard. Install application services such as nginx, PHP
and MySQL separately.

1. Create the VPS and keep the provider console available. Allow SSH at the
   provider firewall. For direct websites also allow TCP 80 and 443.
2. Verify the host key with your initial root or sudo login. Use an SSH alias
   for custom ports. The same alias must reach the same machine as the new
   administrator. Make sure your workstation can use a private key whose
   public key is published by the chosen GitHub account.
3. From a full Git checkout on the workstation, fetch main and preview the
   operation. Replace `GITHUB_USER` with the trusted GitHub username. All
   published keys on that account will be imported.

```sh
git fetch origin main
infra provision web-01 root@web-a GITHUB_USER admin \
  --group production --web --security-updates --dry-run
```

![Provisioning dry run with administrator, repository revision and second-login instructions](../assets/infra-provision.png)

The fetch contacts the Git origin. The dry run reads the local origin/main reference without connecting to the VPS.
Review the server, group, administrator, repository and revision. Only use
a trusted VPS and administrator authorized to receive **the full Git history
of main**. The origin URL must be a credential-free HTTPS or Git SSH URL.
The workstation verifies the published revision after confirmation and
transfers a Git bundle over SSH. Local edits and unpublished commits are
excluded. The server needs no repository credential for this initial setup.

```sh
infra provision web-01 root@web-a GITHUB_USER admin \
  --group production --web --security-updates
```

Choose **Confirm and run** to begin. The command installs Git if missing and runs
`provision.sh` from a temporary checkout. Use the remote password prompts.
The optional `--web` flag opens the host firewall for HTTP and HTTPS.
`--security-updates` enables unattended security updates.

## Verify administrator access

**At the verification pause**, leave the provisioning terminal open. In a
second workstation terminal, establish a fresh key-only administrator session.

```sh
ssh -oControlPath=none -oPreferredAuthentications=publickey admin@web-a
sudo -k
sudo -v
```

Only type `VERIFIED` in the original terminal after both login and sudo work.
This allows provisioning to disable root and password SSH and enable the
firewall. Keep the verified administrator session open while the workstation
reconnects as that account, creates `~/infra-scripts`, builds the CLI
and installs the dashboard shortcut. After successful installation the workstation
registers `admin@web-a` as `web-01`. Test with `infra remote web-01`.

### Resume after an interruption

Check the retained session and [provisioning recovery guide](new-server.md)
before retrying. An interrupted run can leave accounts, firewall changes,
or a private `~/.infra-bootstrap.*` directory on the server.

If host provisioning completed and the administrator checkout has **not**
been created, skip host changes and finish dashboard setup only.

```sh
infra provision web-01 admin@web-a GITHUB_USER admin --group production --finish
```

If `~/infra-scripts` already exists the command refuses to replace it.
Inspect the checkout and revision as the administrator. Once verified,
run `sudo ./scripts/install-infra.sh` there if needed, then register with
`infra servers add web-01 admin@web-a --group production` on the workstation.

For private repositories, configure the administrator's own
[Git access](new-server.md#2-optional-clone-the-private-repository) before
using fleet versions or updates. The original repository URL becomes the
server's origin. Configure any SSH alias it uses in that account's SSH config.
Unattended reports require [separate permissions](#check-several-servers).

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The local dashboard opens instead of the picker | Run `infra` as your regular workstation user. Check `command -v infra` for a different installation. |
| The picker is empty | Run `infra servers` as the same user and check `XDG_CONFIG_HOME`. The picker does not import SSH hosts automatically. |
| SSH refuses the host key | Verify the server identity and fingerprint before updating known hosts. |
| The dashboard works but reports fail | Run the two SSH checks above separately. Check key or agent availability and the exact sudo permission for each report. |
| Invalid inventory from server | Check that the installed server version supports `inventory --json` and that noninteractive shell startup writes no extra text to stdout. |
| A site is absent | Check the group, exact domain or alias, failed hosts and [supported nginx layouts](scripts.md#reading-the-inventory). |
| Version checks fail | Check the SSH login owns the checkout, the branch is main, the tree is clean and the server can read its Git origin. |
| Update stopped after one host | Check that host and rerun `infra versions`. Preview again before proceeding. |
| Provisioning stopped before verification | Keep the original session open. Resolve key selection and sudo access before confirming. |

### Interpret exit codes

- **0** indicates successful execution. Reports can still contain findings.
- **1** can indicate an incomplete report, no matching site or a failed action.
- **2** indicates a diagnostics warning. Read the message.
- **130** indicates cancellation at a management confirmation or an interrupt.
- **255** commonly indicates SSH failure. Check connectivity and authentication
  before deciding whether to retry a remote action.

## Command reference

Use `infra --help` to list commands and `infra COMMAND --help` to inspect
arguments. Uppercase words below stand for values you supply.

### Workstation

| Command | Purpose |
| --- | --- |
| `infra`, `infra remote [NAME]` | Open the picker or one remote dashboard. |
| `infra servers [--json]` | List registered destinations. |
| `infra inventory --server NAME --json` | Fetch one server’s inventory using batch SSH. |
| `infra servers add NAME HOST [--group GROUP]` | Save an SSH destination. |
| `infra servers remove NAME` | Forget a local entry. |
| `infra overview`, `infra find DOMAIN` | List or locate sites. Both accept `--group GROUP`. |
| `infra sites --all`, `infra services --all` | Inspect all sites or services. |
| `infra workers [DOMAIN] --all`, `infra schedules [DOMAIN] --all` | Inspect worker or scheduler status. Replace `--all` with `--group GROUP` to filter. |
| `infra fleet HOST [HOST ...]` | Request monitoring reports by SSH destination. |
| `infra remote NAME ACTION [DOMAIN] [WORKER_GROUP]` | Confirm one [remote action](#run-one-remote-action). |
| `infra versions`, `infra drift` | Compare revisions or configuration. |
| `infra update --server NAME --dry-run` | Preview dashboard updates. Also accepts group or all-server scope. |
| `infra provision NAME HOST GITHUB_USER LOGIN` | Onboard a VPS. Preview first with `--dry-run`. |

### On the Ubuntu server

```sh
sudo infra
sudo infra inventory --json
sudo infra sites
sudo infra site example.com
sudo infra site example.com --interactive
sudo infra services
sudo infra workers example.com
sudo infra schedules example.com
sudo infra monitor
sudo infra history example.com
sudo infra failed example.com
sudo infra manage doctor
```

Omit the domain on workers or schedules for a server-wide summary.
Use `sudo infra manage --help` for other confirmed actions.

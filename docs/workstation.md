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

- [Setup](#connect-your-workstation) and [server registry](#register-and-open-a-server)
- [Server dashboard](#read-the-server-dashboard) and [site inspection](#inspect-a-site)
- [Combined reports](#check-several-servers), [site lookup](#locate-a-site-across-servers) and [worker, scheduler and service checks](#inspect-workers-schedules-and-services)
- [Remote actions](#run-one-remote-action) and [a Laravel deployment walkthrough](#deploy-and-verify-a-laravel-site)
- [Configuration drift](#fleet-maintenance) and [dashboard updates](#update-dashboard-checkouts)
- [Fresh VPS provisioning](#provision-a-fresh-ubuntu-vps) and [recovery](#resume-after-an-interruption)
- [Troubleshooting](#troubleshooting) and [command reference](#command-reference)

The workstation saves SSH destinations and fetches reports on demand.
Configuration and run history stay on each server. Servers continue working
when the workstation is off. No extra listening port or central database is required.

> Screenshots show the actual terminal interface with simulated data. Replace
> the sample hosts, domains, users and groups before running commands.

## Connect your workstation

### Set up the workstation

Use a full checkout with Python 3.9+ at `/usr/bin/python3` and the OpenSSH
client. Install Gum locally for the interactive picker. The plain registry and
reporting commands work without Gum.

From the repository root, check your tools and any existing shortcut.
Git is required for onboarding. Install missing tools with your distribution's
package manager. Run the server installer only on Ubuntu servers.

```sh
/usr/bin/python3 --version
ssh -V
gum --version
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

### Prepare each Ubuntu server

From a trusted, permanent checkout on the server, install Gum and the
`/usr/local/bin/infra` shortcut. If the dashboard already works, skip installation.

```sh
sudo ./scripts/install-infra.sh
sudo infra
```

Confirm the expected sites appear, then choose **Quit**. The shortcut points
into the checkout. Keep the shortcut, checkout and parent directories under
administrator control. The workstation invokes the version installed on each
server. Registering a server does not copy or update scripts.

## Register and open a server

```sh
infra servers add web-01 web-a --group production
infra servers add web-02 web-b --group production
infra servers add staging-01 admin@staging.example.com --group staging
infra servers
infra
```

Here, `web-01` is the **local name** used by `infra remote`, and `web-a` is
the **SSH destination**. Registration saves the entry without connecting.
You can also choose **Add server** in the picker. Leave the name blank to cancel.

![Server picker showing four example servers, their groups and SSH destinations](../assets/infra-servers.png)

Use the arrow keys and Enter to open a server, or run `infra remote web-01`
directly. With no name, `infra remote` opens the same picker as `infra`.
SSH allocates a terminal and runs `sudo /usr/local/bin/infra` on the server.
Enter your remote sudo password there if prompted.

Quit the remote dashboard to return to the picker or your shell.
See [management actions](scripts.md#management-actions) for prerequisites and effects.

### Change or remove an entry

The registry lives at `~/.config/infra/servers.json`, or
`$XDG_CONFIG_HOME/infra/servers.json` when configured. The CLI writes it with
mode 600. It stores names, SSH destinations and groups. Keep credentials in
your usual SSH setup.

Names and groups can contain up to 63 ASCII letters, digits, underscores,
dots or hyphens. Start with a letter, digit or underscore. The default group
is `default`. Duplicate names are rejected. To change a destination or group,
remove the local entry and add it again. Removing an entry leaves the server,
its data and your SSH configuration untouched.

```sh
infra servers remove staging-01
infra servers add staging-01 staging-b --group staging
```

## Read the server dashboard

From the workstation, run `infra remote web-01`. If you are already logged
in to that server, run `sudo infra`. Confirm the hostname in the top line
before selecting anything. Use the arrow keys and Enter to open a row.
Press Escape to leave a view. Choose **Refresh** for a new snapshot.

![Server dashboard showing resource usage, active services and two sites](../assets/infra-dashboard.png)

### Interpret a snapshot

- **CPU, load, RAM and disk** describe the server as a whole. Disk covers
  the root filesystem. Load is the one-minute average.
- **Services** lists selected loaded systemd units. An open circle marks
  a unit outside the active state. Investigate its reported state.
- **Sites** come from enabled nginx configurations recognized by the scripts.
  A custom layout may be missing. On narrow terminals, open a row to see
  fields that do not fit.
- **Workers** shows running processes against configured processes. In this
  example, open `api.example.com` to investigate the missing process.
- **Monitoring** opens backup and configuration checks. **Server diagnostics**
  runs a health check after confirmation and records the result.

## Inspect a site

Open a site to check the application directory, owner, PHP version, aliases,
certificate and queue groups. These fields let you verify which application
a management operation would affect.

![Site inspection menu for example.com with application details and logs](../assets/infra-site.png)

### Investigate a failed request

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

Interactive management works with ordinary SSH and sudo prompts. Combined
reports run unattended. Choose the permission needed for each report.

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

Choose **All sites** for a snapshot of every registered server. Use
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

In the picker, choose **All workers**, **All schedules** or **All services**.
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
  configured. Older inventories may show unknown history status.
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
| `infra remote web-01 scheduler example.com` | Install or update the managed Laravel cron entry and enable exit history. |
| `infra remote web-01 worker-add example.com` | Prompt for a new worker group, connection, queues, process count and visibility timeout. |
| `infra remote web-01 worker-start example.com mail` | Start every process in the managed mail group. |
| `infra remote web-01 worker-stop example.com mail` | Stop that group without changing autostart. |
| `infra remote web-01 worker-restart example.com mail` | Restart that group. Supervisor may wait for active jobs. |

These commands use an interactive SSH terminal, remote sudo and Gum.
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

Enter the existing deployment branch. Migrations default to **Skip**.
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

Choose **Script versions** or **Configuration drift** in the picker, or use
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
crontabs. Open that server's dashboard and choose **Monitoring → Save
baseline** after reviewing its configuration. See [baseline coverage and
limitations](scripts.md#monitoring). The report never accepts changes.
Missing baselines and failed checks produce a nonzero exit. A successful
comparison can still report changes.

### Review a change before accepting it

1. Open `infra remote web-01` and choose **Monitoring → Monitoring report**.
   Review tracked scheduler exits, backup ages and configuration paths.
2. Compare each changed file with the intended server configuration.
   Investigate unexpected edits before replacing the baseline.
3. Choose **Monitoring → Save baseline**. Review the comparison, close the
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

Choose exactly one scope. In the picker, **Update dashboards** offers a group
or all servers. The preview queries up to five hosts concurrently, shows
the installed and proposed revisions and skips current checkouts. If any
preview fails, no updates start. Review the targets and revisions before
selecting **Update dashboards** at the confirmation prompt. **Cancel** is
the default. A dry run never fetches objects or writes the checkout.

![Dashboard update preview with one pending revision and Cancel selected](../assets/infra-update.png)

After confirmation, updates run one SSH destination at a time. Each server
rechecks the checkout, fetches main, checks the approved revision, refuses
divergent history and verifies HEAD after a fast-forward. The first failure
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

Choose **Continue** to begin. The command installs Git if missing and runs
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
reconnects as that account, creates `~/infra-scripts`, and installs Gum
and the dashboard shortcut. After successful installation the workstation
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
- **2** is a CLI usage error or a diagnostics warning. Read the message.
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
| `infra servers` | List registered destinations. |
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

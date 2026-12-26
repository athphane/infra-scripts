# Manage servers from your workstation

Run **`infra` without sudo** on your Linux workstation to choose a server,
find a site or check several servers at once. Run **`sudo infra` on a server**
to manage that machine directly.

The workstation saves a list of SSH destinations and requests fresh reports
on demand. Servers keep their own configuration and run history. They continue
working when your workstation is off. No agent, central database or extra
listening port is required.

## Prepare each Ubuntu server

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

## Set up the workstation

Use a full checkout with Python 3.9+ at `/usr/bin/python3` and the OpenSSH
client. Install Gum locally for the interactive picker. The plain registry and
reporting commands work without Gum.

From the repository root, check whether the shortcut already exists.

```sh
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
infra provision web-01 root@web-a GITHUB_USER admin --group production --web --security-updates --dry-run
```

The dry run uses the local origin/main reference and makes no connections.
Review the server, group, administrator, repository and revision. Only use
a trusted VPS and administrator authorized to receive **the full Git history
of main**. The origin URL must be a credential-free HTTPS or Git SSH URL.
The workstation verifies the published revision after confirmation and
transfers a Git bundle over SSH. Local edits and unpublished commits are
excluded. The server needs no repository credential for this initial setup.

```sh
infra provision web-01 root@web-a GITHUB_USER admin --group production --web --security-updates
```

Choose **Continue** to begin. The command installs Git if missing and runs
`provision.sh` from a temporary checkout. Use the remote password prompts.
The optional `--web` flag opens the host firewall for HTTP and HTTPS.
`--security-updates` enables unattended security updates.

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

## Register and open a server

```sh
infra servers add web-01 web-a --group production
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

Select a site to inspect its logs, workers and schedules. Use **Manage site**
for available actions such as deployment, HTTPS setup and worker restarts.
Check the server, site and account before confirming. **Cancel** is the default.
Quit the remote dashboard to return to the picker or your shell.
See [management actions](scripts.md#management-actions) for prerequisites and effects.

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

## Change or remove an entry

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
infra servers add staging-01 web-b --group staging
```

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
ssh -nT -oBatchMode=yes -oStrictHostKeyChecking=yes web-a 'sudo -n /usr/local/bin/infra inventory --json'
ssh -nT -oBatchMode=yes -oStrictHostKeyChecking=yes web-a 'sudo -n /usr/local/bin/infra monitor'
```

If you grant passwordless sudo, limit it to the exact reporting commands
needed by the account. Keep the entire linked checkout protected from writes
by users who should only read reports. You can skip unattended reporting and
continue using the interactive dashboard.

Filter inventory by group to check only the servers you need.

```sh
infra overview --group production
infra find www.example.com --group production
```

![Example inventory grouped by server, including a worker count mismatch on api.example.com](../assets/infra-overview.png)

Both screenshots use sample data. In the example, `! 2/3` means two of three
configured worker processes are running. A listening backend does not prove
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

### Update dashboard checkouts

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

After confirmation, updates run one SSH destination at a time. Each server
rechecks the checkout, fetches main, checks the approved revision, refuses
divergent history and verifies HEAD after a fast-forward. The first failure
stops the remaining updates. Earlier successes stay in place. After a
timeout or disconnect, verify the affected server before retrying. No
application deployments, package upgrades, service restarts or baseline
changes are requested by the updater.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The local dashboard opens instead of the picker | Run `infra` as your regular workstation user. Check `command -v infra` for a different installation. |
| The picker is empty | Run `infra servers` as the same user and check `XDG_CONFIG_HOME`. The picker does not import SSH hosts automatically. |
| SSH refuses the host key | Verify the server identity and fingerprint before updating known hosts. |
| The dashboard works but reports fail | Run the two SSH checks above separately. Check key or agent availability and the exact sudo permission for each report. |
| Invalid inventory from server | Check that the installed server version supports `inventory --json` and that noninteractive shell startup writes no extra text to stdout. |
| A site is absent | Check the group, exact domain or alias, failed hosts and [supported nginx layouts](scripts.md#reading-the-inventory). |

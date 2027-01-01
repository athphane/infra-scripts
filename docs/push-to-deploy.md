# Push-to-deploy with GitHub Actions

Push a commit whose message begins with lowercase `deploy` to the application's `main` branch and GitHub Actions connects over SSH as
that site's Linux user. The server updates its existing checkout, installs
Composer dependencies, installs npm dependencies, builds assets and runs Artisan
optimization. There are no release directories, symlink switches or maintenance
mode. This is an in-place deployment and requests can observe intermediate files.

Use the [deployment script](../scripts/deploy-laravel.sh) and copy the
[sample workflow](../examples/github-actions/deploy-laravel.yml) into each
**application repository** at `.github/workflows/deploy.yml`. The sample is stored
outside this repository's `.github/workflows` so it does not deploy anything here.

To get started with an existing site:

1. Check the [site prerequisites](#1-prepare-the-existing-site) and give the
   site user [read access to the scripts repository](#2-configure-access-to-the-scripts-repository).
2. Generate a dedicated [Actions SSH key](#3-generate-the-actions-to-server-ssh-key)
   and install its **public** half in the site user's `authorized_keys`.
3. Add the **private** half and connection details as [GitHub Actions secrets](#5-configure-github-repository-secrets).
4. Copy and customize the [workflow](#6-save-and-customize-the-workflow) in the app
   repository. For PHP-FPM restarts, configure the [limited sudo rule](#8-allow-the-site-user-to-restart-php-fpm)
   before enabling the workflow's restart command.
5. [Test the SSH deployment](#9-test-and-operate-deployments), then push the
   workflow to the application's `main` branch.

The workflow uses `appleboy/ssh-action` at version `v1.2.5`. It still needs a GitHub
runner, which opens SSH; Composer and the asset build run on your server. No app
checkout or PHP/Node installation is needed on the runner. Update the action's
version deliberately when adopting a newer release.

## 1. Prepare the existing site

Complete the [initial Laravel deployment](laravel-deployment.md) first. This guide
uses site user `example_com`, checkout `/srv/www/example.com`, branch `main` and PHP
8.4. Replace these for your site. The script requires:

- An existing checkout owned by the site user, already on the deployment branch.
- No staged changes, tracked-file modifications or untracked files. Runtime files
  such as `.env`, `vendor`, `node_modules`, built assets and logs must be ignored.
- A configured, untracked `.env`, committed `composer.lock`, and an npm lockfile
  (`package-lock.json` or `npm-shrinkwrap.json`).
- An npm-based `package.json` with a `build` script. This script does not implement
  pnpm, Yarn or Bun deployment; it refuses a `packageManager` pin to another manager.
- Git, OpenSSH, `flock`, Composer, Node/npm and `/usr/bin/php8.4`, with the PHP
  extensions and Node/npm versions required by the app.
- Writable Laravel runtime directories and group-readable public files/uploads,
  as described in the initial deployment guide.

For sites created by these scripts, ensure the app's committed `.gitignore` also
covers `/logs/` and `/tmp/`, which belong to the site's runtime layout. Keep
generated assets such as `/public/build/` ignored too. Commit ignore changes in
the app repository and apply them to the server before enabling automated deploys.

Use `auto` in place of a version number to follow the isolated account's
single managed FPM pool across [PHP switches](scripts.md#switch-phpsh).
Existing workflows with an explicit version keep that pin. Change the argument
in the application repository once to opt in. If you enabled the optional FPM
restart, review its versioned command and sudoers rule after each switch.

The script selects the
versioned PHP binary for Composer and Artisan and temporarily places that version
on `PATH` for Composer scripts and npm hooks that invoke `php`. It does not change
the system PHP default or restart FPM.

The existing site user's GitHub deploy key remains in `~/.ssh/config`. Verify its
repository access interactively once, including SSH host-key verification:

```sh
sudo -iu example_com
cd /srv/www/example.com
git ls-remote origin HEAD
exit
```

Automated Git access uses batch mode and strict host-key checking with that same
SSH configuration. It cannot answer password/passphrase or unknown-host prompts.
If the repository key requires an agent, that agent must be available to the
deployment session; the bootstrap's unencrypted repository key needs no agent.

## Optional deployment messages

For Actions deployments, set the optional repository secret
`DEPLOY_REPORT_CONFIG_JSON` to the JSON object below. The workflow writes it
to a private temporary file on the server for the duration of the run.

To enable reporting for a site user across manual runs as well, create a private file at
`~/.config/infra-scripts/deploy-report.json` (mode 600, outside the application
checkout). Set `DEPLOY_REPORT_CONFIG` to select another file, for example when
one account deploys several sites. Manual deployments need an executable
`tui/infra-tui` in the infra-scripts checkout. Reporting requires GNU `timeout`
and Linux UUID support.

When reporting is configured, the example workflow downloads the Linux AMD64
binary from [v0.1.0](https://github.com/athphane/infra-scripts/releases/tag/v0.1.0)
into the temporary checkout. The server needs `curl`, `sha256sum`, glibc 2.34 or
later and permission to execute files there. No Go installation is needed.
The workflow checks the pinned SHA-256 before running the binary. A failed
download, checksum or startup check stops the deployment. The exit trap removes
the temporary checkout and any temporary configuration on success or failure.
When upgrading, update the release URL and checksum together.

Example configuration:

```json
{
  "url": "https://hub.example.com/api/messages",
  "secret": "replace-with-a-random-per-site-signing-secret",
  "app": "example-app",
  "environment": "production",
  "context": {"team": "web", "region": "primary"}
}
```

Only `url` and `secret` are required. The app defaults to the checkout directory
name. To attach additional data without changing the sender, set
`DEPLOY_REPORT_CONTEXT_JSON` to a JSON object when invoking the script.
Its keys override matching top-level `context` keys for that run. Context and
Git commit subjects are visible to the receiver. Keep credentials out of them.

The script posts JSON over HTTPS. Verify `X-Hub-Signature-256` against
`sha256=` followed by the lowercase hex HMAC-SHA256 of the **raw request body**
using the site's secret and a constant-time comparison. Use the event `id` as a
unique key and group events by `correlation_id`. Both messages are independent
and the terminal message includes the start time and full stage timeline.

| Field | Meaning |
| --- | --- |
| `schema_version`, `id`, `correlation_id` | Envelope version (1), unique event ID, and deployment UUID. |
| `type`, `source`, `subject`, `time` | Event type (`deployment.started`, `deployment.succeeded` or `deployment.failed`), producer, app identifier and UTC event timestamp. |
| `context` | User-supplied metadata for routing, filtering or display. |
| `data` | App, environment, hostname, checkout path, requested branch and PHP version, migration and worker options, status, timestamps, elapsed seconds, stage, timeline, exit code and an explicit validation error when available. Command failures report their stage and exit code. |
| `data.git` | SHA before deployment, fetched target SHA, observed checkout SHA, incoming commit count, and target commit metadata (falling back to checkout commit when the target is unknown). Fields remain null until observed. |
| `data.github` | Available trigger metadata including repository, workflow, actor, ref, triggering SHA, event name, run ID, number, attempt and run URL. Existing SSH workflows can copy the sample workflow's `envs` line to forward these values. |

Reporting starts after argument, non-root user, path format and PHP version
format checks. It covers the script through its final Artisan step. Commands
the caller runs afterward (such as a PHP-FPM restart) have their own outcome.
The checkout SHA describes files on disk. An in-place build failure can leave
that SHA ahead of the last successful deploy.

Delivery is best effort. Each message has a six-second process timeout (plus
one second for forced termination), with no persistent queue or retry.
Delivery failures warn on stderr and preserve the deployment exit code. A
missing terminal event can mean the host stopped or the message was lost.

## 2. Configure access to the scripts repository

Set the application repository's Actions **variable** `INFRA_REPOSITORY` to the
clone URL of the repository where you publish the deployment script and its
reporting helper. Each run clones its `main` branch into a private temporary
directory on the server, logs the script revision and removes the directory on
exit. The only deployment file in the application is `.github/workflows/deploy.yml`.

For a public scripts repository, an HTTPS clone URL is sufficient. For a private
repository, give the site user read access and verify the Git host key once.
If the application and scripts use different keys on the same Git host, add an
SSH host alias for the scripts key to that user's existing `~/.ssh/config`.
Use the alias in the clone URL, for example `git@infra-git:example-org/infra-scripts.git`.
As the site user, verify the selected URL before enabling the workflow:

```sh
GIT_SSH_COMMAND='ssh -o BatchMode=yes -o StrictHostKeyChecking=yes' \
  git ls-remote --exit-code git@infra-git:example-org/infra-scripts.git refs/heads/main
```

## 3. Generate the Actions-to-server SSH key

Generate a dedicated Ed25519 key on your own computer, once per site:

```sh
ssh-keygen -t ed25519 \
  -f ~/.ssh/github_actions_example \
  -C "GitHub Actions: example.com"
```

This produces `github_actions_example` (private) and `github_actions_example.pub`
(public). Store the private key in the application's GitHub Actions secret, not
on the server. If you choose a passphrase, store it in the optional passphrase
secret described below. Never commit either private key or passphrase.

There are two independent connections:

- **Actions → server:** this new key authenticates the workflow as `example_com`.
- **Server → GitHub:** the site's existing read-only repository deploy key lets
  Git fetch the application. `github-deploy.sh` configures this second connection;
  it does not authorize incoming Actions connections.

For four sites, create four Actions keys and store each private key only in its
own application repository. Multiple workflows for the same site can share that
site's key. Sharing one key across all four users also works, but every repository
holding it can then authenticate as any of those four users.

## 4. Authorize the public key for the site user

Using your existing administrator session on the server, switch to the site user:

```sh
sudo -iu example_com
umask 077
mkdir -p ~/.ssh
chmod 700 ~/.ssh
touch ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
nano ~/.ssh/authorized_keys
```

Append the entire **public** key from `github_actions_example.pub` as one new line.
Preserve existing keys. You can prefix the new line with `restrict`:

```text
restrict ssh-ed25519 YOUR_PUBLIC_KEY_DATA GitHub Actions: example.com
```

Use your actual public-key data, not this placeholder. `restrict` permits the
remote commands needed here while disabling forwarding and PTY allocation. The
sample action does not request a PTY. Exit back to the administrator afterward.

The resulting file is `/home/example_com/.ssh/authorized_keys`, owned by
`example_com`. Add the key to the site's user, not the administrator or root. No
sudo access is needed for the app deployment itself. The optional PHP-FPM restart
needs the limited rule in section 8. Repeat for each site's user/key pair.

If SSH has a custom `AllowUsers`, `AllowGroups`, `DenyUsers` or `Match` policy,
confirm it permits the site user. Also ensure the SSH port is reachable from
the GitHub-hosted runner; adjust the workflow's `port` if yours is not 22.

## 5. Configure GitHub repository secrets

On the server, obtain the SSH server's Ed25519 host fingerprint from your trusted
administrator session:

```sh
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub -E sha256
```

Copy the `SHA256:...` value. This identifies the **server**, not the Actions key.
All four sites on that server can use the same host, port and host fingerprint.

In each application's **Settings → Secrets and variables → Actions → Repository
secrets**, configure:

| Secret | Value |
| --- | --- |
| `DEPLOY_HOST` | Server hostname or IP; no `ssh://` prefix |
| `DEPLOY_USER` | This site's Linux user, such as `example_com` |
| `DEPLOY_SSH_KEY` | Entire private key, including BEGIN/END lines and newlines |
| `DEPLOY_SSH_PASSPHRASE` | Optional; only needed if that private key has a passphrase |
| `DEPLOY_HOST_FINGERPRINT` | Server's verified `SHA256:...` host fingerprint |

Alternatively, use the GitHub CLI on your own computer to upload the private key
directly from its file without printing it. Replace the repository name:

```sh
gh secret set DEPLOY_SSH_KEY --repo example-org/example-app \
  < ~/.ssh/github_actions_example
```

The sample reads an unset optional passphrase secret as an empty value. Keep host
fingerprint verification enabled. If the server is rebuilt and its host key
changes, verify the new fingerprint through a trusted session before updating it.

## 6. Save and customize the workflow

Copy [deploy-laravel.yml](../examples/github-actions/deploy-laravel.yml) into the
application repository as `.github/workflows/deploy.yml`. Change the final command:

```sh
bash "$work/infra/scripts/deploy-laravel.sh" \
  /srv/www/example.com main auto
```

To deploy another branch, update all three occurrences: the `push.branches`
entry, the job's `github.ref` condition and the script's branch argument. The
server checkout must already be on that branch. The job condition also prevents
manual runs from another branch. Change `port` and `command_timeout` if needed.

The default deployment runs these steps, stopping on the first failure:

1. Validate ownership, branch, clean checkout and prerequisites; lock the checkout.
2. Fetch the configured branch from `origin` and fast-forward to it. This is the
   equivalent of a fast-forward-only pull, with an extra check rejecting local
   commits ahead of or diverged from the remote. Incoming tracked `.env` is refused.
3. `composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader`.
4. `npm ci --include=dev`, then `npm run build`.
5. `php artisan optimize --no-interaction` using the selected PHP version.

The deployment job checks the message of the triggering commit. For a push with
multiple commits, only the final commit counts. Manual runs use the same check.
Start the message with lowercase `deploy`, for example `deploy: release updates`.
The workflow passes the checked SHA to the script, so subsequent pushes cannot
change which revision that run deploys. Standalone invocations without
`DEPLOY_COMMIT_SHA` still deploy the fetched branch tip.

## 7. Enable app-specific deployment steps when needed

Append `--migrate` to run `php artisan migrate --force --no-interaction` after the
asset build and before optimization. This is opt-in because it changes the
production database. Only enable it for migrations suitable for unattended
execution on your live site.

For [Supervisor queue workers](laravel-workers.md), append `--queue-restart`:

```sh
bash "$work/infra/scripts/deploy-laravel.sh" \
  /srv/www/example.com main 8.4 --migrate --queue-restart
```

This signals `queue:restart` after optimization; workers finish their current
jobs and Supervisor starts them again. The command and workers must share the
same application cache configuration. It does not wait for every worker to exit
or verify Supervisor health. For an app using Horizon, use `--horizon-terminate`
instead, with its existing process manager configured to restart Horizon. Choose
only one of the worker options. Neither installs or configures a worker manager.

Other app-specific tasks, such as restarting a sub-minute scheduler, remain
explicit additions to your deployment process. The script never generates an
`APP_KEY`, seeds data, rewrites `.env`, changes file ownership or reloads services.

## 8. Allow the site user to restart PHP-FPM

This is a one-time administrator task on the server. The deployment script keeps
running as the site user; only the specific service restart uses sudo. These
examples use Ubuntu's `php8.4-fpm.service` and `/usr/bin/systemctl`. Confirm your
installed version and command path first:

```sh
command -v systemctl
systemctl list-unit-files 'php*-fpm.service'
```

As the administrator, edit a dedicated sudoers file with `visudo`, which checks
its syntax before saving:

```sh
sudo visudo -f /etc/sudoers.d/deploy-example-com-php-fpm
```

Add this single line, replacing the username, PHP version and command path to
match the server:

```sudoers
example_com ALL=(root) NOPASSWD: /usr/bin/systemctl restart php8.4-fpm.service
```

Set the file's ownership and permissions, then validate the complete sudo policy:

```sh
sudo chown root:root /etc/sudoers.d/deploy-example-com-php-fpm
sudo chmod 0440 /etc/sudoers.d/deploy-example-com-php-fpm
sudo visudo -c
sudo -l -U example_com
```

The rule grants passwordless access to that exact command and arguments. Keep the
`.service` suffix in both the rule and deployment command. Do not grant unrestricted
`systemctl`, wildcard service names, a root shell or `NOPASSWD: ALL`. Review the
user's existing sudo rules and group memberships too: this rule does not remove
broader privileges already granted elsewhere. Keep the unit, its drop-ins, PHP-FPM
configuration and any commands it starts owned by root and unwritable by the site
user.

Test as the site user from your administrator session. This actually restarts
PHP-FPM and can briefly interrupt requests:

```sh
sudo -iu example_com
sudo -k -n /usr/bin/systemctl restart php8.4-fpm.service
/usr/bin/systemctl is-active --quiet php8.4-fpm.service
exit
```

`-k` ignores cached sudo authentication for the test. `-n` makes sudo fail instead
of prompting for a password, so it works in a noninteractive Actions SSH session.
No sudo password belongs in GitHub secrets. If sudo reports that a password is
required, check the exact username, executable path and arguments against the
rule. If a custom sudo policy requires a terminal, have the administrator adjust
that policy for this user before retrying; the workflow uses no PTY.

After this test succeeds, uncomment the final two commands in the sample
workflow, immediately after the deployment script:

```sh
sudo -n /usr/bin/systemctl restart php8.4-fpm.service
/usr/bin/systemctl is-active --quiet php8.4-fpm.service
```

The workflow's `set -e` stops it on an unsuccessful deployment, restart or service
check. The restart runs only after the app deployment succeeds. A failed restart
does not roll back app files already deployed, and an active service still needs
an application smoke test. The deployment script itself never restarts FPM.

Restarting `php8.4-fpm.service` affects **every pool and site using PHP 8.4** on
this server, even when each pool has its own Linux user. It also clears that FPM
service's OPcache. If you prefer a graceful reload, grant the exact `reload`
command instead of `restart` and change the workflow to match; confirm the unit
supports reload first. Separate site users do not isolate service restarts.

To revoke the restart permission, remove this dedicated sudoers file as the
administrator and run `sudo visudo -c` again. Remove or comment out the workflow's
restart commands at the same time.

## 9. Test and operate deployments

Before committing the workflow, verify the dedicated Actions key can log in
as the intended site user. Verify the SSH host fingerprint on first connection:

```sh
ssh -i ~/.ssh/github_actions_example -o IdentitiesOnly=yes example_com@YOUR_SERVER id -un
```

Commit and push the workflow in the app repository. Pushes to `main` and manual runs deploy only commits with the required prefix.
Read the **Deploy over SSH** step's logs for progress, failures and the deployed
commit. Verify the application afterward, including login/uploads and workers
when applicable.

GitHub concurrency permits one active deployment per repository and keeps the
latest pending run; it does not interrupt the active run when a new push arrives.
A nonblocking server-side `flock` also prevents this script from overlapping with
another invocation for the same checkout, including manual ones. Its stable lock
file lives in Git metadata as `infra-deploy.lock`; never delete it to bypass an
active deployment. Different sites can deploy independently.

The script runs without root and therefore does not write the administrative
`status.sh` run history. GitHub Actions logs are the deployment record. A failed
command returns failure to Actions and prevents later steps; completed Git,
dependency, build and database changes remain. There is no automatic rollback.
Inspect the failed step, fix the cause and rerun. Cancelling/timing out a workflow
does not guarantee the remote process has stopped; check for a running deployment
before retrying or modifying the checkout. Never use `git reset --hard` or delete
runtime data just to clear a failed deployment.

For `command not found`, check the site user's noninteractive SSH `PATH`. The
repository's Node installer installs system-wide Node/npm; a private nvm setup
needs explicit initialization before invoking the script. For authentication
errors, distinguish Actions-to-server authorization from server-to-GitHub access.
For a dirty checkout or wrong branch, inspect and reconcile it as the site user;
the script deliberately does not discard edits or switch branches.

References: [appleboy/ssh-action](https://github.com/appleboy/ssh-action),
[GitHub Actions secrets](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets),
[GitHub deployment concurrency](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/control-deployments),
[OpenSSH authorized keys](https://man.openbsd.org/sshd.8#AUTHORIZED_KEYS_FILE_FORMAT),
[sudoers manual](https://www.sudo.ws/docs/man/sudoers.man/).

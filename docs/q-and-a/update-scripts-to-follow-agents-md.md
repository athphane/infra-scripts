# Update Scripts to Follow AGENTS.md

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/af03228b-e3f7-4013-ae16-8684312ca610>

Conversation date: 2026-10-29 (UTC). This is a historical Q&A record.
Questions are reproduced with minor whitespace cleanup; large diagnostic pastes are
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

follow the [AGENTS.md](../../AGENTS.md) guideline and update the currently written scripts

### Answer received

Updated all five scripts to follow AGENTS.md: clearer names, one statement per line, logical spacing, expanded commands, and straightforward conditionals.

Bash syntax, basic input checks, and `git diff --check` passed. Provisioning wasn’t run; ShellCheck isn’t installed.

## 2. Question or request

i want each script to have a full documentation of sorts that says exactly what each script does.

### Answer received

Added detailed documentation at the top of all five scripts covering usage, arguments, prerequisites, exact actions, files and services affected, reruns, failure behavior, and limitations.

Only comments changed. Bash syntax and whitespace checks passed.

## 3. Question or request

So I want a "server provision" script as well.

This is essentially the script that I will run on a brand new machine as the root user (or already created user) depending on how I get it.

This provision script shuold do a couple of things.

- Load my public keys from Github
- Harden SSH
- Harden Login
- Configure proper fail2ban
- setup UFW
- Generate a new user to log in as for normal server use.
- Install some basic system packages that might be necessary.

### Answer received

I’m making the GitHub account and login name command-line arguments. The script will install the keys first, then wait for you to verify a second SSH session before disabling root/password SSH and enabling UFW. The new account will use a local password for sudo; SSH will require keys.

## 4. Question or request

Which GitHub username and server login username should the script use? I can also make both required command-line arguments.
both

Should UFW allow web traffic by default?
SSH only; opt in to ports 80/443

### Answer received

Added [provision.sh](../../scripts/provision.sh) with full documentation.

```bash
sudo ./scripts/provision.sh GITHUB_USER LOGIN_USER
# Also allow HTTP/HTTPS:
sudo ./scripts/provision.sh GITHUB_USER LOGIN_USER --web
```

It imports GitHub keys, creates the administrator, configures sudo, hardens SSH/login settings, enables UFW and fail2ban, and installs basic packages. It requires verifying a second SSH session before applying access restrictions.

ShellCheck, input checks, and OpenSSH configuration validation passed. Full provisioning on a fresh Ubuntu VM remains untested.

## 5. Question or request

this is a great start. commit.

### Answer received

Committed as `2bf13ad` — `Add Ubuntu server provisioning and document infrastructure scripts`.

Working tree is clean.

## 6. Question or request

[pasted-text.txt](t3-context://v1/file/file_7c2b219d-ccbb-48a3-8732-273f73505fa9)

Take a look at this and see if the provision script could be made better.

### Answer received

Updated [provision.sh](../../scripts/provision.sh) with useful improvements from the attachment:

- Package-lock timeout and download retries.
- Missing SSH host-key generation.
- Optional `--security-updates`, with automatic reboots disabled.
- fail2ban readiness checks.
- `ncdu`, `logrotate`, and reboot-required reporting.

I excluded Forge-specific credentials/callbacks, public database bindings, and changes that weaken kernel protections. Swap remains a separate configuration choice.

ShellCheck and input, SSH-policy, and readiness tests pass. Full Ubuntu VM provisioning remains untested. Changes are uncommitted.

## 7. Question or request

I want to make setting up swap part of the script. It should set up at least 2x the RAM of the system, but maximum 4GB.

### Answer received

Added automatic swap setup to [provision.sh](../../scripts/provision.sh):

- Target: **twice RAM, capped at 4 GiB**.
- Existing active swap counts toward the target.
- Creates `/swapfile.infra` for any shortfall and persists it in `/etc/fstab`.
- Checks disk space and preserves existing swap without resizing it.

Sizing tests, ShellCheck, and existing checks pass. Actual swap activation remains untested on a VM. Changes are uncommitted.

## 8. Question or request

Now i want scripts that will install nginx, php, nodejs, python 3.12.

These should be individual scripts.

later on, we'

### Answer received

I’ll inspect the existing setup script so the individual installers follow the same conventions and include full documentation.

## 9. Question or request

Your message cuts off at “later on, we’”. What did you want to add, and do you have preferred PHP and Node.js versions? Python will be pinned to 3.12 as requested.
later on we will call these scripts ina bigger script as required.

### Answer received

Added four documented, independently callable installers:

```bash
sudo ./scripts/install-nginx.sh
sudo ./scripts/install-php.sh
sudo ./scripts/install-nodejs.sh
sudo ./scripts/install-python.sh
```

They support future orchestration with noninteractive installs and nonzero exit codes on failure. Python targets 3.12; the others use configured repository versions.

ShellCheck and mocked installer checks pass. Actual Ubuntu installations remain untested. Changes are uncommitted.

## 10. Question or request

are there any sections from the [provision.sh](../../scripts/provision.sh) that you can put into it's own smaller script files? might be good for management of the repo.

### Answer received

Split it into six documented helpers under [scripts/lib/provision](../../scripts/lib/provision):

- `packages.sh`
- `swap.sh`
- `user.sh`
- `ssh.sh`
- `firewall.sh`
- `updates.sh`

`provision.sh` remains the entry point, controlling validation, backups, confirmation, cleanup, and execution order. Helpers are sourced functions, not standalone commands.

ShellCheck and both test suites pass. Changes remain uncommitted.

## 11. Question or request

the install php script needs to be way more smarter. I need it to use the ondrej guy's repository so that I can install any version of PHP i want.

Additionally, I essentially need all php extensions that are needed for modern day PHP deployments. This means for a Laravel project I need a lot of extensions ya know.

Here is a sample list of what I would like installed.

bcmath, bz2, calendar, curl, dba, exif, ftp, gd, gmp, igbinary, imagick, intl, ldap, mbstring, mongodb, mysqli, odbc, opcache, pcntl, pdo_mysql, pdo_odbc, pdo_pgsql, pdo_sqlite, redis, soap, shmop, sockets, sqlite3, sysvmsg, sysvsem, sysvshm, xdebug, xsl, zip

Availability and names of the extensions MAY DIFFER across PHP versions. Some extensions might be bundled together with other extensions in other versions.

### Answer received

Updated [install-php.sh](../../scripts/install-php.sh):

```bash
sudo ./scripts/install-php.sh 8.4
```

It adds Ondřej’s PPA, installs the selected version, handles bundled extension packages, and verifies your full extension list plus Laravel basics in CLI/FPM.

Missing extensions cause failure with a detailed report. To explicitly accept unavailable extensions:

```bash
sudo ./scripts/install-php.sh 7.4 --allow-missing
```

ShellCheck and mapping tests pass. Actual multi-version Ubuntu installation remains untested. Changes are uncommitted.

## 12. Question or request

I feel like allow missing might need to be the default behavior. the script should just install whatever it is able to and report back on what was not installable/d

### Answer received

Changed. The default now installs available extensions and reports missing CLI/FPM modules without failing.

```bash
sudo ./scripts/install-php.sh 8.4
```

Use `--require-all` for strict checking. Package installation and service errors still fail.

Tests and ShellCheck pass.

## 13. Question or request

now I would like a script that will install Docker on the system. Some systems I might want to install Docker on it. However, I want it installed in such a way that it doesnt ignore UFW ya know. How about Docker rootless? Is that something we should do?

### Answer received

Yes—rootless Docker is a good fit for these app servers.

Added [install-docker.sh](../../scripts/install-docker.sh):

```bash
sudo ./scripts/install-docker.sh YOUR_LOGIN_USERNAME
```

It installs Docker, Compose, and Buildx; masks rootful Docker; requires active UFW; and defaults published ports to loopback. Run containers **without sudo**, using host Nginx for public HTTPS.

ShellCheck and mocked configuration tests pass. Actual rootless startup and external UFW blocking still need VM testing. Changes are uncommitted.

## 14. Question or request

You have any recommendations on any extra features to add in?

### Answer received

Yes. I’d prioritize these additions:

1. **`doctor.sh` — server health checks**
   Check SSH policy, UFW, fail2ban, swap persistence, running services, PHP extensions, Docker rootless mode, disk space, and pending reboots. Read-only by default.

2. **Real Ubuntu VM tests**
   Provision a fresh VM, reboot it, and verify SSH access, sudo, swap, service startup, and Docker/UFW behavior from another machine. This is the biggest current validation gap.

3. **Independent database installers**
   Add MySQL, PostgreSQL, and Redis installers with loopback binding, explicit versions where practical, and separate database/user creation commands.

4. **`worker.sh` — application background services**
   Generate systemd units for Laravel queues, Horizon, Node apps, and Python apps, with restart policies, application-user ownership, and logs. Include scheduler timers.

5. **Backup and restore scripts**
   Database dumps, application uploads, configuration backups, retention, off-server storage, and a restore-verification command.

6. **PHP production configuration**
   Separate installation from configuration: disable Xdebug for production, configure OPcache, set upload limits, and manage FPM pool settings and log rotation.

7. **Third-party update policy**
   Explicitly decide how Ondřej PHP and Docker packages receive updates. Adding their repositories alone doesn’t include them in unattended upgrades. [Ubuntu documentation](https://ubuntu.com/server/docs/how-to/software/automatic-updates/)

8. **The orchestration script you mentioned**
   Select components and versions through a config file, show a plan before execution, and record each step’s result without logging secrets.

My next picks would be **`doctor.sh` and VM testing**, followed by database installers and workers.

## 15. Question or request

Let's make the doctor.sh script and per database install scripts.

### Answer received

Added:

- `doctor.sh` — read-only health checks, including PHP extensions and optional rootless Docker checks.
- `install-mysql.sh`
- `install-postgres.sh`
- `install-redis.sh`

```bash
sudo ./scripts/doctor.sh --docker-user YOUR_USERNAME
sudo ./scripts/install-postgres.sh
```

Database installers use loopback bindings, back up configuration, and preserve existing data and credentials.

ShellCheck and targeted tests pass. Full Ubuntu VM testing remains outstanding. Changes are uncommitted.

## 16. Question or request

does the postgres thing install as a cluster? is that needed? I normally configure servers that are like just running one postgres server on the one VPS/VM

### Answer received

Yes, but **“cluster” here means one PostgreSQL instance managing its databases**, not multiple servers.

On Ubuntu, PostgreSQL names that instance something like `16/main`:

- `16` is the PostgreSQL version.
- `main` is the instance name.
- That instance can contain multiple application databases.

Our installer expects exactly one `main` cluster on your VPS. It doesn’t configure replication, extra machines, or high availability.

So it matches your usual setup: **one PostgreSQL server on one VPS/VM**. The terminology is just confusing.

## 17. Question or request

I want to provide Valkey as a Redis alternative also.

### Answer received

Added [install-valkey.sh](../../scripts/install-valkey.sh):

```bash
sudo ./scripts/install-valkey.sh
```

It binds to loopback, enables protected mode, backs up configuration, and verifies readiness. Redis and Valkey installers now reject conflicting installations; `doctor.sh` recognizes both.

ShellCheck and existing tests pass. Actual Ubuntu installation remains untested. Changes are uncommitted.

## 18. Question or request

this is all great. commit.

### Answer received

The commit failed because the GPG unlock dialog timed out. All changes remain staged.

Unlock your signing key, then I can retry the commit.

## 19. Question or request

commit no gpg key

### Answer received

Committed unsigned as `7fd0268`. Working tree is clean; your GPG settings are unchanged.

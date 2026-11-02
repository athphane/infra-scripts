# Simplify Infrastructure Scripts

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/01a1e925-cd03-45fa-b762-2a766435d355>

Conversation date: 2026-10-29 (UTC). This is a historical Q&A record.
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

take a look at what ~/legacy-infra tried to do. I do not want that whole shebang. I would like a much simpler set of scripts i can run that can achieve the same thing.

### Answer received

The old project bundles two jobs: creating cloud infrastructure and configuring applications on each server. Most of its complexity comes from keeping OpenTofu, Ansible, encrypted state, and YAML inventories in sync.

The useful core is much smaller: install server packages, add an isolated site, create its database, and enable HTTPS. I’m narrowing the replacement around explicit commands you run over SSH, with ordinary nginx and PHP configuration you can edit afterward.

## 2. Question or request

I found a Forge-style setup: server provisioning, isolated PHP sites, nginx/TLS, MySQL, Docker, and Cloudflare tunnels. Should the simpler scripts configure a server you create yourself, or also create cloud servers and DNS records?
Configure an existing Ubuntu server; manage cloud/DNS manually

### Answer received

Created a simpler set of scripts in [infra-scripts](../../README.md):

- `setup.sh` — install web packages, MySQL, or Docker.
- `site.sh` — create isolated PHP, static, or proxy sites.
- `database.sh` — create a database with generated credentials.
- `https.sh` — configure Let’s Encrypt HTTPS.

Cloud servers and DNS stay manual. The README includes commands, tunnel setup, and differences from the old project.

Syntax and invalid-input checks passed. Server provisioning remains untested; nothing was installed locally, and `~/legacy-infra` is untouched.

## 3. Question or request

i initialized git. can you commit this as approrpiate. we're then going to get into the details for each feature ok

### Answer received

Committed as `3d99826` — `Add initial Ubuntu server management scripts`.

Working tree is clean; Bash syntax checks passed. Ready to work through each feature.

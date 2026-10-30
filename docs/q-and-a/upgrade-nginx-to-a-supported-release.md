# Upgrade NGINX to a Supported Release

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/729ba78b-a0a5-4d63-99a3-cecfb3bc7339>

Conversation date: 2026-10-30 (UTC). This is a historical Q&A record.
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

NGINX 1.24 appeared old. Request: review the supplied upgrade guide, improve its commands, and install from a newer upstream repository. The pasted guide included incomplete repository/key URLs and specific release claims; the answer below corrects the approach.

(Large pasted output/guide summarized.)

### Answer received

Updated [install-nginx.sh](../../scripts/install-nginx.sh) to use the [official stable repository](https://nginx.org/en/linux_packages.html), with:

- Signing-key and package-origin checks.
- Configuration backups and preservation.
- Module compatibility checks.
- Configuration validation before restarting.

`setup.sh` now uses the same installer. Seven mocked scenarios, installer checks, and Bash syntax checks passed.

No live server was upgraded. On the Ubuntu target, run:

```sh
sudo ./scripts/install-nginx.sh
```

## 2. Question or request

would running the script again update the system to use this updated nginx repository?

### Answer received

Yes. Running the updated installer again will configure the official NGINX stable repository and upgrade NGINX to its latest available stable package:

```sh
sudo ./scripts/install-nginx.sh
```

It backs up existing configuration, preserves sites, validates the configuration, and restarts NGINX. It stops if it detects incompatible module packages or unsupported configuration.

This upgrades NGINX and its tooling; it doesn’t perform a full system upgrade.

## 3. Question or request

commit and push

### Answer received

Committed as `b04f585` and pushed to `origin/main`.

Tests passed. Working tree is clean.

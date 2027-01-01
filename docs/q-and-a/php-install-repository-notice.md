# PHP Install Repository Notice

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/787085ac-8547-48ad-b54c-d7d338efab8a>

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

Here is a message I got when I was running the php install script.

```
PPA publishes dbgsym, you may need to include 'main/debug' component
Repository: 'Types: deb
URIs: https://ppa.launchpadcontent.net/ondrej/php/ubuntu/
Suites: noble
Components: main
'
Description:
This repository is in process of being merged into https://packages.sury.org/php/;

For Ubuntu Resolute, https://packages.sury.org/php/ is the canonical way of getting PHP packages, for previous releases, I will provide a simple way how to migrate to the new repositories in upcoming weeks, you can still use this repository for Ubuntu Jammy and Ubuntu Noble.
More info: https://launchpad.net/~ondrej/+archive/ubuntu/php
```

> **Update** — The old PPA is now frozen. Follow the [migration guide](../operations.md#php-repository-and-composer) for existing servers.

### Historical answer

That’s an informational notice, **not an installation error**.

- **`dbgsym` / `main/debug`** concerns optional debugging symbols. You don’t need it for normal PHP CLI/FPM use.
- **The migration notice** says Ubuntu Noble (24.04), which your output identifies, can continue using the PPA. Ubuntu Resolute uses the new repository.

The script prints this when it runs `add-apt-repository` in [install-php.sh](../../scripts/install-php.sh:57). There’s no need to change the Noble installation based on this message alone; the [PPA also lists Noble as supported](https://launchpad.net/~ondrej/+archive/ubuntu/php).

This excerpt doesn’t show whether installation finished. If it stopped, the lines after this notice should contain the actual error.

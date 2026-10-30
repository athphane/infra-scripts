# Diagnose PHP 8.4 Installer Hang

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/0396f744-95df-4ee4-a5a3-63be5ed4591d>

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

The PHP 8.4 installer stopped showing progress after installing repository prerequisites. It was interrupted with Ctrl-C. The traceback showed add-apt-repository blocked in a Launchpad API request, although the Ondrej PPA was already enabled.

(Large pasted output/guide summarized.)

### Answer received

It stalled contacting Launchpad to re-register the PPA that your output shows was already configured.

Updated [install-php.sh](../../scripts/install-php.sh) to skip registration when an enabled PHP PPA exists. Detection supports both `.list` and `.sources` files. Tests passed; no packages were changed here.

After copying the updated scripts to the server, rerun:

```bash
sudo ./scripts/install-php.sh 8.4
```

## 2. Question or request

commit and push

### Answer received

Committed as `dd8dc7f` — `Skip PHP PPA registration when already configured`.

Pushed to `origin/main`.

# PHP 8.4 Composer Deprecation Warnings

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/508a825e-02de-43e5-8eba-7253c944d6b4>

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

PHP 8.4 FPM validation succeeded, but /usr/bin/composer emitted deprecated implicit-nullable parameter and E_STRICT warnings from /usr/share/php/Composer, followed by its root-user warning. What should be changed?

(Large pasted output/guide summarized.)

### Answer received

PHP-FPM passed validation. The warnings come from Ubuntu’s older Composer libraries under PHP 8.4.

Updated both installers to use [official Composer](https://getcomposer.org/download/) with checksum verification and the selected PHP CLI. Mocked failure tests and existing PHP/installer/history checks pass; server installation remains untested.

Copy the updated scripts to the server, then rerun:

```sh
sudo ./install-php.sh 8.4
```

Run application Composer commands as the site user.

## 2. Question or request

commit

### Answer received

Committed as `09bfc71` — `Install verified upstream Composer for PHP compatibility`.

Existing NGINX changes remain uncommitted.

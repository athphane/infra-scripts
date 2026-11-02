# Install MySQL 8.4

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/2f78dad8-9b5e-4c63-a545-e7180199ce5e>

Conversation date: 2026-10-30 (UTC). This is a historical Q&A record.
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

The server reported Ubuntu MySQL 8.0.46. Request: install MySQL 8.4 instead.

(Large pasted output/guide summarized.)

### Answer received

Updated the installer to use Oracle’s **MySQL 8.4 LTS** repository, with backups before upgrading and version verification afterward.

Run the updated scripts on your Ubuntu server:

```sh
sudo ./scripts/install-mysql.sh
```

`setup.sh mysql` also uses this installer. It backs up existing databases under `/root/mysql-backup.*` and restarts MySQL, so allow downtime.

Mocked upgrade and safety checks passed. The Ubuntu server itself hasn’t been upgraded from this Arch workspace.

## 2. Question or request

commit and push

### Answer received

Committed as `359e7ac` — “Install MySQL 8.4 LTS from Oracle's APT repository” — and pushed to `origin/main`.

## 3. Question or request

admin@server:~/infra-scripts$ ./scripts/database.sh test_database
Error: Database names must contain only lowercase letters and digits.

allow undescores

### Answer received

Updated `database.sh` to allow underscores, including `test_database`. Grants remain restricted to the exact database. Validation tests passed.

```sh
sudo ./scripts/database.sh test_database
```

Changes are not yet committed or pushed.

## 4. Question or request

commit and push

### Answer received

Committed as `538d381` — “Allow underscores in application database names” — and pushed to `origin/main`. Tests passed.

## 5. Question or request

I want the created username associated with the database to be suffixed with `_user`

### Answer received

Updated: `database.sh test_database` now creates username `test_database_user`, with matching credentials and grants.

Database names are limited to 27 characters so the suffixed username fits MySQL’s limit. Tests passed. Changes are not yet committed or pushed.

# Transfer a MySQL database between servers

This guide moves the `example_com` application database from **server A** (source)
to **server B** (destination) over SSH, then connects the Laravel app on B to it.
Replace the database name if the source uses a different one.

For a full Laravel file/environment/database migration into a fresh destination,
use the [export/import migration script](laravel-migration.md). This guide covers
the database transfer separately, including existing destination databases.

Run commands as your normal administrator user, using `sudo` where shown. The
examples assume the repository is at `~/infra-scripts` on both servers and that
nginx, PHP, MySQL, and the destination site have already been installed/configured.
The transfer key belongs to the administrator doing the copy, not the PHP site
user. It is separate from the GitHub deploy key.

## 1. Generate a transfer key on server A

On **A**:

```sh
mkdir -p ~/.ssh
chmod 700 ~/.ssh

ssh-keygen -t ed25519 \
  -f ~/.ssh/server_b_transfer \
  -C "server A to server B"

cat ~/.ssh/server_b_transfer.pub
```

Choose a passphrase when prompted if desired; SSH/scp will ask for it when using
this key. If this key file already exists, reuse it or choose a different filename;
do not overwrite a key you are already using.

Copy the entire public key line printed by `cat`. The private file
`~/.ssh/server_b_transfer` stays on A. Do not copy it to B or add it to GitHub.

## 2. Authorize the public key on server B

Use your existing SSH connection from your computer to log in to **B** as the
administrator who will receive the backup. On **B**:

```sh
mkdir -p ~/.ssh
chmod 700 ~/.ssh

nano ~/.ssh/authorized_keys
```

Paste A's public key on a new line. Preserve the existing keys, then save and exit.

```sh
chmod 600 ~/.ssh/authorized_keys
```

These files should belong to the logged-in administrator. Do not use `sudo nano`
for this step. B's SSH port must be reachable from A through both its host and
provider firewalls; MySQL port 3306 does not need to be exposed.

## 3. Test A's connection to B

On **A**, replace `ADMIN_USER` and `SERVER_B_IP` with B's receiving administrator
username and IP address:

```sh
ssh -i ~/.ssh/server_b_transfer \
  -o IdentitiesOnly=yes \
  ADMIN_USER@SERVER_B_IP
```

On the first connection, verify B's host fingerprint before accepting it. To see
B's Ed25519 host fingerprint through your existing trusted connection or provider
console, run this on **B**:

```sh
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

After the test login succeeds, type `exit` to return to A. If B uses a custom SSH
port, add `-p PORT` to `ssh`; use uppercase `-P PORT` with `scp` below.

## 4. Back up the database on A

For the final cutover, put A's app in maintenance mode and stop its queue workers,
scheduled writes, and schema changes. Keep B's app/workers offline during restore.
Laravel maintenance mode alone does not stop all background writes.

On **A**:

```sh
cd ~/infra-scripts

sudo ./scripts/mysql-backup.sh backup example_com "$HOME/example-com.sql.gz"

sudo chown "$(id -un):$(id -gn)" "$HOME/example-com.sql.gz"
```

The backup starts as a root-owned mode-600 file. `chown` lets your administrator
read it for `scp` while keeping it private. Use a new filename for another export;
the script refuses to overwrite an existing backup.

By default, MySQL authentication uses local root over a Unix socket. For a source
server that requires a MySQL password, create a private config file on A:

```sh
sudo touch /root/mysql-transfer.cnf
sudo chmod 600 /root/mysql-transfer.cnf
sudo nano /root/mysql-transfer.cnf
```

Preserve any existing settings you need. Enter the actual credentials in the
editor:

```ini
[client]
user=root
password=YOUR_MYSQL_PASSWORD
host=127.0.0.1
```

Then add `--defaults-file /root/mysql-transfer.cnf` to the backup command. Use
`socket=/path/to/mysql.sock` instead of `host` if your account uses a Unix socket.
SSH authentication and MySQL authentication are independent; no MySQL password
needs to be sent to B.

## 5. Copy the backup from A to B

On **A**, as the administrator who generated the transfer key:

```sh
scp -i ~/.ssh/server_b_transfer \
  -o IdentitiesOnly=yes \
  "$HOME/example-com.sql.gz" \
  ADMIN_USER@SERVER_B_IP:~/example-com.sql.gz
```

Run `scp` without `sudo` so it uses your administrator's key and known-hosts file.
Choose another destination filename if B already has a backup you want to retain;
`scp` itself can overwrite files.

If you prefer not to authorize A on B, your computer can relay the transfer using
its existing SSH access to both servers instead:

```sh
scp -3 admin@SERVER_A:~/example-com.sql.gz admin@SERVER_B:~/example-com.sql.gz
```

## 6. Restore into B's database

Log in to **B** as the receiving administrator:

```sh
cd ~/infra-scripts
```

The destination database and its app user must exist. If `laravel.sh` or
`database.sh` already created them, skip creation. Otherwise:

```sh
sudo ./scripts/database.sh example_com
```

For an empty destination:

```sh
sudo ./scripts/mysql-backup.sh restore example_com "$HOME/example-com.sql.gz"
```

Type `example_com` at the confirmation prompt. If B already contains tables, views,
routines or events, restore refuses to continue unless you explicitly replace it:

```sh
sudo ./scripts/mysql-backup.sh restore example_com "$HOME/example-com.sql.gz" --replace
```

Replacement validates the compressed file and saves B's current database under
`/var/lib/infra-scripts/backups/` before dropping/recreating it. If the safety
backup fails, replacement stops. Imports are not transactional: a later SQL error
can leave partial data. Keep the app offline and inspect failures before retrying.
There is no automatic rollback. Only restore trusted dumps.

B's database users and passwords are unchanged. Use B's credentials from:

```sh
sudo cat /root/database-example_com.txt
```

The restore command can also use `--defaults-file` if B needs password-based
MySQL administration.

## 7. Connect Laravel and finish cutover

Deploy matching application code and uploaded files separately. SQL backups do
not contain `.env`, code, Redis data or uploaded files.

Configure B's Laravel `.env` with:

- B's database host, database name, username and password.
- A's original production `APP_KEY`, so existing encrypted application data remains
  readable. Do not generate a new key when migrating this existing app.
- B's appropriate cache/queue/session connections and other service settings.

Run deployment commands as the PHP site user on **B**:

```sh
sudo -iu example_com
cd /srv/www/example.com

php artisan optimize:clear
php artisan migrate --force
php artisan storage:link
php artisan optimize
```

Skip `storage:link` if the link already exists. Verify B, switch traffic, then
bring it out of maintenance mode with `php artisan up` and start its workers and
scheduler. Keep A from accepting new writes during the cutover.

Use compatible Oracle MySQL 8.0/8.4 versions and clients. The script requires
InnoDB base tables and retains source `DEFINER` clauses and explicit schema
references in stored objects. See the [backup script reference](scripts.md#mysql-backupsh)
for compatibility, safety backups, and run history details. Live cross-server
migration has not yet been tested.

Gzip checks detect transfer damage, not SQL compatibility or authenticity. Archives
are compressed, not encrypted at rest. Existing backup output files are never
overwritten. Ordinary table data can move to a differently named database, but
explicit schema references and DEFINER accounts may require changes before import.
Use matching MySQL versions or a supported upgrade direction; these dumps are not
a downgrade or cross-fork migration tool. See the
[mysqldump reference](https://dev.mysql.com/doc/refman/8.4/en/mysqldump.html).

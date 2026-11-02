# Install and manage local databases

Run these commands as your administrator from a full repository checkout on the
Ubuntu server. Installers require sudo, APT access and systemd. They are intended
for fresh/simple servers; reruns can update packages and restart services.
No installer opens public database ports or deletes data as a migration step.

## 1. Install MySQL 8.4 LTS

```sh
sudo ./scripts/install-mysql.sh
sudo mysql
```

Supported installer targets are Ubuntu 22.04/24.04 amd64. It configures Oracle's
signed HTTPS repository and pins MySQL packages to 8.4. `setup.sh mysql` uses the
same installer. Both MySQL and MySQL X bind to `127.0.0.1`, through
`/etc/mysql/mysql.conf.d/90-infra-local.cnf`.

You do not supply a MySQL password to the installer. It expects local root socket
authentication and does not set/change root's password. A sudo prompt concerns
your Linux administrator password, which is separate from MySQL authentication.
Existing custom authentication may prevent verification and needs manual review.

## 2. Upgrade an existing MySQL 8.0 server

Stop application writes, workers, scheduled writes and DDL, and plan downtime.
The installer supports MySQL 8.0.35+ or an existing 8.4 server. Before MySQL
package installation it validates the current server, refuses accounts using
`mysql_native_password`, and creates a locked all-database dump including users,
routines and events. Review/migrate legacy authentication to
`caching_sha2_password` separately; the script never rotates passwords for you.

```sh
sudo ./scripts/install-mysql.sh
mysql --version
sudo mysql --execute 'SELECT VERSION();'
```

Inspect the printed `/root/mysql-backup.*` directory and verify the resulting
server before resuming writes. Package scripts may restart the server, and the
installer restarts it to apply loopback settings. Failed dumps stop installation;
later failures retain completed changes and backups.

This is not a cluster/replication upgrade tool or a MySQL Shell upgrade checker.
Review schema compatibility and rehearse recovery separately. Reinstalling 8.0
over an upgraded 8.4 data directory is not a supported rollback. The all-database
dump contains version-specific system tables; it is not the app-only archive
used by `mysql-backup.sh` or a safe cross-major system-table import.

## 3. Create an application's MySQL database

```sh
sudo ./scripts/database.sh example_com
sudo cat /root/database-example_com.txt
```

This creates database `example_com` and password-authenticated accounts
`example_com_user` for `localhost` and `127.0.0.1`, granting only that database.
Names start with a lowercase letter and contain lowercase letters, digits and
underscores, maximum 27 characters so `_user` fits MySQL's username limit.
`example-com` is rejected. Underscores are supported and grants match them literally.

The script generates a 48-character hexadecimal password and saves it with all
connection keys in the root-only mode-600 file shown above. It prints the path,
not the password. Copy the values into the application's `.env` locally; no
password argument is accepted. If `laravel.sh` created the database, skip this step.

Creation is deliberately not repeatable: an existing database, matching username
at any host, or credential file causes refusal. SQL is not transactional; a failure
can leave partial accounts/schema plus the saved credentials. Inspect those objects
before retrying. Do not delete the file and rerun to rotate a production password.

## 4. Optional: install PostgreSQL instead

```sh
sudo ./scripts/install-postgres.sh
sudo -u postgres psql
```

PostgreSQL uses the configured Ubuntu repository default. Ubuntu's `VERSION/main`
"cluster" means one database-server instance on this VM managing multiple databases;
it does not mean multiple machines, replication or high availability.

The installer requires exactly one cluster named `main`. It backs up its config,
sets `listen_addresses=127.0.0.1`, enables/restarts it and verifies readiness through
the postgres OS user. It preserves `pg_hba.conf`, ports, passwords, roles and data.
Ambiguous multi-cluster configuration is refused; major-version migrations and
application roles/databases remain manual. `database.sh` is MySQL-only.

## 5. Optional: install Redis or Valkey

Choose one, depending on application support and repository availability:

```sh
sudo ./scripts/install-redis.sh
# Alternative, on a server without Redis:
sudo ./scripts/install-valkey.sh
```

Both default to `127.0.0.1:6379`, set protected mode, back up configuration, then
enable/restart and verify their service. Their installers refuse an installed or
running alternative because the port is shared. They do not migrate existing data
or create Redis-compatible binary symlinks for Valkey.

Redis uses `/etc/redis/redis.conf` and a final `/etc/redis/infra-local.conf` include.
Valkey uses `/etc/valkey/valkey.conf` and `/etc/valkey/infra-local.conf`. Managed
includes enforce the binding/protected-mode settings; other auth settings remain.
Custom passwords/ACLs/ports can make unauthenticated readiness checks fail.
Fresh local access is not isolated per Linux user; app ACLs, persistence/eviction
policy and authentication need separate configuration.

## 6. Check services or move a MySQL database

```sh
sudo ./scripts/doctor.sh
sudo ./scripts/status.sh
```

Configuration backups use `/root/postgres-config.*`, `/root/redis-config.*`, or
`/root/valkey-config.*`. They are distinct from data backups and run summaries.

For exporting a MySQL app from A, copying it over SSH, and restoring to B, use the
[server-to-server transfer guide](mysql-server-transfer.md). It includes transfer
keys, confirmation, replacement safety dumps, destination credentials and Laravel
APP_KEY handling. Code, uploaded files, `.env` and Redis data must move separately.

References: [MySQL upgrade prerequisites](https://dev.mysql.com/doc/refman/8.4/en/upgrade-prerequisites.html)
and [Valkey installation](https://valkey.io/topics/installation/).

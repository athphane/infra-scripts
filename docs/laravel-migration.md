# Migrate an existing Laravel site

`scripts/migrate-laravel.sh` packages an installed site on the old server and
imports it into a **fresh destination** with a dedicated Linux user, PHP-FPM
pool, nginx configuration and MySQL database. It reuses `site.sh`, `database.sh`
and `mysql-backup.sh`. No SSH keys or DNS records are changed.

This provides a repeatable file, database and environment transfer. The source
stays live; the imported app stays in maintenance mode for verification and
cutover. Import refuses existing sites, users, databases and saved credentials.
It cannot overwrite or refresh the sites
already present on the destination.

## Requirements

- A full infra-scripts checkout on each server; run as an administrator with sudo.
- An installed Laravel source with `artisan`, `vendor/`, built public assets and
  a single `.env`. PHP and rsync must be available on the source.
- Build the Go CLI on both servers with `sudo ./scripts/install-infra.sh` or
  `(cd tui && go build -o infra-tui .)` before exporting or importing.
- GNU tar, coreutils and gzip on both servers. Install nginx, Composer, curl and
  the matching PHP CLI/FPM version on the destination.
- Oracle MySQL 8.0 or 8.4 on both servers, with the same major/minor version and
  compatible patch levels. Use the same architecture for copied dependencies.
- Local root MySQL socket authentication, as used by the database scripts.
  Source `.env` must declare `DB_CONNECTION=mysql`, host `localhost` or
  `127.0.0.1`, port 3306 and a literal database name of at most 27 characters.
- A literal, nonempty original `APP_KEY` and an HTTP(S) `APP_URL` matching the
  destination domain. URL-based database connections, interpolated required
  settings, duplicate keys and multiline dotenv values require separate review.
  File-based Laravel maintenance mode is required.

Only use trusted application code and SQL backups. Checksums detect transfer
damage; they do not establish who created a bundle. Bundles contain plaintext
credentials, encryption keys and database data. Keep their directories mode 700
and transfer them over SSH.

SQL dumps retain stored-object `DEFINER` accounts and explicit schema references,
as described in the [MySQL transfer guide](mysql-server-transfer.md). The database
name is retained, but source-specific accounts may still need review. A failed
SQL import can leave partial data; the destination stays offline for inspection.

## 1. Export on the old server

Choose a new bundle directory outside the application. Its parent must exist.
For example:

```sh
sudo ./scripts/migrate-laravel.sh export \
  /home/example-site/example.com \
  /var/backups/example-com-migration \
  8.4
```

The optional PHP version defaults to the source CLI's major/minor version. Pass
the application's actual FPM version if the system CLI differs.

Export snapshots application files using rsync, fixes the old absolute
`public/storage` symlink to a relative one, and dumps the database named in
`.env`. It packages code, Git metadata, installed dependencies, built assets and
local uploads. Runtime caches, framework files, logs, site `tmp`/`logs` directories
and the Vite hot file are excluded. External symlinks and unsafe archive entries
are refused. An incomplete export is not published; existing bundle directories
are never overwritten.

The published bundle contains `files.tar.gz`, `database.sql.gz`, `source.env`
and `manifest.json` with versions, architecture and SHA-256 hashes. Files are
private. The source application, workers and services are not stopped or modified.

A live snapshot is for staging: files and SQL are captured at different moments.
For a final transfer, put the source in maintenance mode and stop its queue
workers, scheduled writes and deployments before exporting. A final fresh
import is possible; refreshing an already-imported destination needs a separate,
reviewed sync/restore using its backups. Do not delete destination resources just
to force this script to rerun.

## 2. Transfer directly or through your workstation

Make the bundle readable to the transferring administrator, keeping it private:

```sh
sudo chown -R "$(id -un):$(id -gn)" /var/backups/example-com-migration
```

From your workstation, relay it using the SSH access you already have to both
servers. SSH config aliases, ports and identity files remain under your control:

```sh
scp -3 -r admin@OLD_SERVER:/var/backups/example-com-migration \
  admin@NEW_SERVER:~/example-com-migration
```

Alternatively, download it to a private local directory and upload that directory
to the new server. Check available disk space: export uses a temporary file tree
plus compressed archives; import retains a private recovery copy on the new
server. Never put the bundle in a web-served directory or commit it to Git.

## 3. Import on the new server

Use a new dedicated user. The database keeps its source name; the script generates
fresh destination database passwords and keeps the original app encryption key.
Use aliases for any additional app hostnames, such as an admin subdomain:

```sh
sudo ./scripts/migrate-laravel.sh import \
  example.com example_com "$HOME/example-com-migration" \
  --alias admin.example.com
```

The import verifies a private copy of every payload before provisioning. It
creates `/srv/www/example.com`, the `example_com` user and PHP-FPM pool, and the
source-named database with its new local login. Files are extracted as the site
user, with the destination kept in maintenance mode before the app is installed.
The original `.env` is retained except for database keys, which are replaced with
the newly generated destination settings. The installed `.env` is mode 600.

The restore uses `mysql-backup.sh`'s existing terminal confirmation: type the
database name shown in the prompt. No passwords appear in command arguments or
the migration script's output. The script checks database health, installed PHP
requirements, migration status and a local HTTP preview, then regenerates Laravel
caches. It does not run migrations, seed data, regenerate the app key or process
queued jobs. The destination remains in maintenance mode after a successful import.

Recovery payloads, the original environment, an empty destination database backup
and preview artifacts remain root-private under
`/var/lib/infra-scripts/migrations/example.com.XXXXXX/`. Fresh database credentials
are also saved by `database.sh` at `/root/database-DATABASE.txt`. Run results appear
in the normal `status.sh` history. Partial imports retain their resources and
recovery files for inspection; rerunning does not silently adopt or overwrite them.

## 4. Finish service setup and cutover

Review the migrated app's service dependencies, queue workers, scheduler and
external storage settings. Remote storage credentials are retained; S3/R2 objects,
Redis data and files outside the source application are not copied. Compose files
are flagged for separate review. Container daemons/images/volumes, screenshot
services such as Gotenberg, deploy SSH keys and certificates are not migrated or
started automatically. Use `install-docker.sh` and the [Docker guide](docker.md)
where needed, keeping image versions aligned with the source.

Verify the new copy before changing DNS. Configure certificates for all names
with `https.sh`, as described in the [script reference](scripts.md#httpssh), once
validation can reach the new server. Review any pending migrations displayed by
the script. Keep the source from accepting new writes during the final cutover.
Only after the final data transfer and verification, bring the destination up:

```sh
sudo -u example_com bash -c \
  'cd /srv/www/example.com && php8.4 artisan up'
```

Start its reviewed workers/scheduler and remove disposable transfer copies when
you no longer need them. Retain your recovery backups according to your policy.

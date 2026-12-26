# Deploy a Laravel application

This example deploys `example-org/example.com` at `example.com`, owned by the
Linux user `example_com`, with PHP 8.4 and MySQL. Substitute your own repository,
domain and username. Start as your normal sudo-capable
administrator in a full `~/infra-scripts` checkout. Install nginx, PHP 8.4, MySQL,
Git and OpenSSH first using the [new-server guide](new-server.md).

## 1. Prepare a fresh site and deploy key

```sh
cd ~/infra-scripts
sudo ./scripts/install-infra.sh
sudo ./scripts/laravel.sh example.com example_com example-org/example.com 8.4
```

The script creates the site/user and PHP-FPM pool, then generates a dedicated
Ed25519 key at `/home/example_com/.ssh/infra_deploy_ed25519`. Add the printed public
key at `example-org/example.com` → Settings → Deploy keys. Leave write access unchecked.
The private key stays on the server; it is separate from the infra-scripts key
and any server-to-server transfer key.

It records the key in the site user's `~/.ssh/config` under `Host github.com`, so
Git selects it automatically when that user runs GitHub SSH commands. Existing
SSH entries are preserved. For an already deployed site, configure an existing
key without rerunning the fresh-site bootstrap:

```sh
sudo ./scripts/github-deploy.sh /srv/www/example.com /home/example_com/.ssh/infra_deploy_ed25519
```

Type `continue` only after adding it. Verify GitHub's host fingerprint when SSH
asks. The script clones as the site user into
`/home/example_com/infra-checkout-example.com`, copies the repository including Git
metadata to `/srv/www/example.com`, and creates database `example_com` with login
`example_com_user`. It prints the root-only credential file path.

This requires a fresh site, user and database. It does not adopt resources created
manually. Rerun the identical command to resume completed stages. Checkpoints
are in `/var/lib/infra-scripts/laravel/example.com/`; differing arguments are refused.
A `.started` stage without its `.done` marker requires inspecting/repairing partial
resources before removing that stage marker. An incomplete clone also needs
inspection. Do not delete checkpoints simply to force another deployment.

An alternative for manual setup is:

```sh
sudo ./scripts/site.sh example.com example_com php direct 8.4
sudo ./scripts/database.sh example_com
```

Choose this instead of `laravel.sh`, not in addition. You must then create a
repository-specific deploy key, clone to a staging directory and copy into the
already-created site directory yourself. The bootstrap refuses repositories with
top-level `tmp` or `logs`, since those paths belong to the site's runtime layout.

## 2. Read the database credentials and switch users

As the administrator, read the saved credentials locally:

```sh
sudo cat /root/database-example_com.txt
sudo -iu example_com
cd /srv/www/example.com
```

There is no generated Linux password for this site user. Sudo, if prompted, asks
for your administrator password. PHP-FPM does not need a login password. Run Git,
Composer, package-manager builds and Artisan as the site user so generated files
have the right owner.

## 3. Configure the environment

For a fresh app without an existing environment file:

```sh
cp .env.example .env
chmod 600 .env
nano .env
```

Set production settings and the credentials from the saved file:

```dotenv
APP_ENV=production
APP_DEBUG=false
APP_URL=https://example.com
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=example_com
DB_USERNAME=example_com_user
DB_PASSWORD=YOUR_GENERATED_DATABASE_PASSWORD
```

The earlier app review found Redis defaults. If starting without Redis/workers,
review whether this app can use `SESSION_DRIVER=file`, `CACHE_STORE=file`, and
`QUEUE_CONNECTION=sync`. Configure its other service credentials too. These are
application choices; the bootstrap does not edit `.env` or run repository code.

For an existing production app, restore its database/uploads and preserve its
original `APP_KEY`. Follow the [MySQL transfer guide](mysql-server-transfer.md).
Do not generate a replacement key for migrated encrypted data.

## 4. Install dependencies and initialize a fresh app

This example assumes PHP 8.4+ and npm/Vite for the application. Inspect
the current app's `composer.json`, `package.json` and lockfiles before using these
commands; the app repository is independent of these scripts.

Still as `example_com`, for an npm project:

```sh
composer install --no-dev --prefer-dist --optimize-autoloader
php artisan key:generate
php artisan migrate --force
php artisan storage:link
npm ci --include=dev
npm run build
php artisan optimize
```

Only run `key:generate` for a genuinely new application. Skip `storage:link` if it
already exists. Use the app's pinned package manager if it has changed. Review
migrations before production execution. The earlier review found a user seeder
with the password `password`; do not run that seeder unchanged. If this is still
a Filament app with the command available, create an administrator interactively:

```sh
php artisan make:filament-user
```

Queue workers and application-specific scheduled tasks are optional and configured
separately. For Supervisor-managed `queue:work` processes, run these as your
administrator after configuring the app and installing its dependencies:

```sh
sudo ./scripts/install-supervisor.sh
sudo ./scripts/laravel-worker.sh example_com /srv/www/example.com 8.4 redis \
  --processes 2 --queue high,default
```

Replace `redis` with the actual connection name in `config/queue.php`. This starts
processing jobs immediately as the site user. It is never called by bootstrap,
migration or stack setup. See [Laravel queue workers](laravel-workers.md) for
defaults, timeouts, logging, multiple groups and deployment restarts. Horizon
requires its own configuration; avoid starting duplicate consumers inadvertently.

### Optional: enable Laravel's scheduler

Once the app is configured and its dependencies are installed, run this separately
as your administrator (exit the site-user shell first):

```sh
cd ~/infra-scripts
sudo ./scripts/laravel-scheduler.sh example_com /srv/www/example.com 8.4
```

This adds `schedule:run` every minute to `example_com`'s own crontab, using
`/usr/bin/php8.4`. It is optional and never runs as part of the bootstrap,
migration or stack setup. The cron daemon must already be installed and running.
The app path must be absolute and use only letters, digits, slashes, dots,
underscores and hyphens. Artisan is not executed during installation.

The script preserves other jobs and manages one marked scheduler block per
isolated user. Reruns update that block, including its app path or PHP version;
identical reruns make no changes. An unmarked scheduler entry stops installation
for manual review. Changed crontabs get private backups under
`/var/lib/infra-scripts/backups/`. Scheduler stdout/stderr go to `/dev/null`.
The system journal records the scheduler process exit code. See
[monitoring](scripts.md#monitoring) for history and upgrades. Configure
application logging for individual task results.

Before enabling this on a migrated site, disable any previous systemd scheduler
service/timer and remove any duplicate system-wide cron entry. The script only
inspects the selected user's crontab. Inspect or remove the marked block with:

```sh
sudo crontab -u example_com -l
sudo crontab -u example_com -e
```

## 5. Verify ownership and uploads

Nginx's master runs as root; workers run as `www-data`. The dedicated PHP-FPM
pool runs as `example_com:example_com`. The script adds `www-data` to the
`example_com` group, not the other way around.

Laravel needs owner-write access to `storage` and `bootstrap/cache`. If ownership
was changed by a root deployment, return to the administrator and repair it:

```sh
exit
sudo chown -R example_com:example_com /srv/www/example.com
sudo -u example_com chmod -R u+rwX \
  /srv/www/example.com/storage \
  /srv/www/example.com/bootstrap/cache
```

Nginx also needs group read/traverse access to public files and public uploads.
Check permissions inherited from the app checkout; `cp -a` preserves its modes.
Avoid making `.env` readable to nginx. Site creation supplies private upload/temp
and session directories, but does not fix all Laravel directory modes after cloning.

New PHP pools set `upload_max_filesize` to 32M and `post_max_size` to 33M.
Nginx allows 33 MiB per PHP request, including all files and form fields.
For an existing site, run
[`sudo ./scripts/set-upload-limit.sh example.com`](scripts.md#set-upload-limitsh)
using its primary domain. The bootstrap does not configure production Xdebug.

## 6. Configure DNS and HTTPS

As your administrator, after DNS and inbound ports 80/443 reach this server:

```sh
cd ~/infra-scripts
sudo ./scripts/https.sh example.com YOUR_EMAIL
sudo certbot renew --dry-run
sudo ./scripts/doctor.sh
```

Visit the application and test login, uploads and database-backed pages. Confirm
any required workers/schedules separately. For tunnel hosting pass `tunnel` as
the fifth argument to `laravel.sh` in step 1 and configure edge HTTPS/connector
routing yourself; `https.sh` is for direct sites.

## 7. Enable push-to-deploy

For subsequent updates, follow [push-to-deploy with GitHub Actions](push-to-deploy.md).
It uses a separate Actions-to-server SSH key, logs in as this site's user and
runs the reusable in-place deployment script. The sample workflow belongs in
the application repository. Migrations and worker restarts are optional flags.

# Deploy a Laravel application

This example deploys `athphane/athfan.com` at `athfan.com`, owned by the Linux user
`athfan_com`, with PHP 8.4 and MySQL. Start as your normal sudo-capable
administrator in a full `~/infra-scripts` checkout. Install nginx, PHP 8.4, MySQL,
Git and OpenSSH first using the [new-server guide](new-server.md).

## 1. Prepare a fresh site and deploy key

```sh
cd ~/infra-scripts
sudo ./scripts/laravel.sh athfan.com athfan_com athphane/athfan.com 8.4
```

The script creates the site/user and PHP-FPM pool, then generates a dedicated
Ed25519 key at `/home/athfan_com/.ssh/infra_deploy_ed25519`. Add the printed public
key at `athphane/athfan.com` → Settings → Deploy keys. Leave write access unchecked.
The private key stays on the server; it is separate from the infra-scripts key
and any server-to-server transfer key.

It records the key in the site user's `~/.ssh/config` under `Host github.com`, so
Git selects it automatically when that user runs GitHub SSH commands. Existing
SSH entries are preserved. For an already deployed site, configure an existing
key without rerunning the fresh-site bootstrap:

```sh
sudo ./scripts/github-deploy.sh /srv/www/athfan.com /home/athfan_com/.ssh/infra_deploy_ed25519
```

Type `continue` only after adding it. Verify GitHub's host fingerprint when SSH
asks. The script clones as the site user into
`/home/athfan_com/infra-checkout-athfan.com`, copies the repository including Git
metadata to `/srv/www/athfan.com`, and creates database `athfan_com` with login
`athfan_com_user`. It prints the root-only credential file path.

This requires a fresh site, user and database. It does not adopt resources created
manually. Rerun the identical command to resume completed stages. Checkpoints
are in `/var/lib/infra-scripts/laravel/athfan.com/`; differing arguments are refused.
A `.started` stage without its `.done` marker requires inspecting/repairing partial
resources before removing that stage marker. An incomplete clone also needs
inspection. Do not delete checkpoints simply to force another deployment.

An alternative for manual setup is:

```sh
sudo ./scripts/site.sh athfan.com athfan_com php direct 8.4
sudo ./scripts/database.sh athfan_com
```

Choose this instead of `laravel.sh`, not in addition. You must then create a
repository-specific deploy key, clone to a staging directory and copy into the
already-created site directory yourself. The bootstrap refuses repositories with
top-level `tmp` or `logs`, since those paths belong to the site's runtime layout.

## 2. Read the database credentials and switch users

As the administrator, read the saved credentials locally:

```sh
sudo cat /root/database-athfan_com.txt
sudo -iu athfan_com
cd /srv/www/athfan.com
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
APP_URL=https://athfan.com
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=athfan_com
DB_USERNAME=athfan_com_user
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

The earlier thread identified PHP 8.4+ and npm/Vite for this application. Inspect
the current app's `composer.json`, `package.json` and lockfiles before using these
commands; the app repository is independent of these scripts.

Still as `athfan_com`, for the reviewed npm project:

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

Queues, Horizon, scheduler services and the previously identified scheduled
embeddings command need separate configuration. No worker installer exists here.

## 5. Verify ownership and uploads

Nginx's master runs as root; workers run as `www-data`. The dedicated PHP-FPM
pool runs as `athfan_com:athfan_com`. The script adds `www-data` to the
`athfan_com` group, not the other way around.

Laravel needs owner-write access to `storage` and `bootstrap/cache`. If ownership
was changed by a root deployment, return to the administrator and repair it:

```sh
exit
sudo chown -R athfan_com:athfan_com /srv/www/athfan.com
sudo -u athfan_com chmod -R u+rwX \
  /srv/www/athfan.com/storage \
  /srv/www/athfan.com/bootstrap/cache
```

Nginx also needs group read/traverse access to public files and public uploads.
Check permissions inherited from the app checkout; `cp -a` preserves its modes.
Avoid making `.env` readable to nginx. Site creation supplies private upload/temp
and session directories, but does not fix all Laravel directory modes after cloning.

Nginx's request-body limit is 32 MiB. PHP's existing `upload_max_filesize` and
`post_max_size` may be smaller; tune and validate the selected PHP configuration
separately. The bootstrap does not configure upload sizes or production Xdebug.

## 6. Configure DNS and HTTPS

As your administrator, after DNS and inbound ports 80/443 reach this server:

```sh
cd ~/infra-scripts
sudo ./scripts/https.sh athfan.com YOUR_EMAIL
sudo certbot renew --dry-run
sudo ./scripts/doctor.sh
```

Visit the application and test login, uploads and database-backed pages. Confirm
any required workers/schedules separately. For tunnel hosting pass `tunnel` as
the fifth argument to `laravel.sh` in step 1 and configure edge HTTPS/connector
routing yourself; `https.sh` is for direct sites.

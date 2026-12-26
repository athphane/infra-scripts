# Root login → production Laravel site

Use Ubuntu **24.04 LTS amd64**, PHP **8.4**, MySQL and direct nginx hosting.
Run each step in order; stop if a command fails.

Replace `SERVER_IP`, `YOUR_GITHUB_USERNAME`, `example.com`, `example_com`,
`example-org/infra-scripts`, `example-org/website` and `you@example.com`.
`admin` is your server administrator; `example_com` is the isolated website user.
Site usernames use lowercase letters, digits and underscores, up to 27 characters.

Before starting:

- Add your computer's SSH public key to your GitHub account.
- Allow SSH and TCP 80/443 in the provider firewall. Keep its console available.
- Check the app supports PHP 8.4 and the installed Node version. This guide uses
  npm, a committed `composer.lock`, an npm lockfile and a `build` script.
- Commit app ignore rules for `.env`, `/vendor/`, `/node_modules/`,
  `/public/build/`, `/logs/` and `/tmp/` before cloning onto the server.
  Keep Laravel's normal runtime ignore rules too.
- Examples assume the app's default/deployment branch is `main`.

## 1. Log in as root and get the scripts

From your computer:

```sh
ssh root@SERVER_IP
```

On the server, as root:

```sh
apt-get update
apt-get install -y git ca-certificates
git clone https://github.com/example-org/infra-scripts.git /opt/infra-scripts
cd /opt/infra-scripts
```

For a private scripts repository, first configure a read-only deploy key using
[these instructions](new-server.md#2-optional-clone-the-private-repository).
Use its SSH clone URL above, with `/opt/infra-scripts` as the destination.
Keep credentials outside the checkout.

## 2. Create the administrator and secure SSH

Still as root:

```sh
./scripts/provision.sh YOUR_GITHUB_USERNAME admin --web --security-updates
```

Set the administrator's sudo password when prompted. When provisioning pauses,
open a **second terminal on your computer**:

```sh
ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no admin@SERVER_IP
sudo -k
sudo -v
```

Once key login and sudo both work, type `VERIFIED` in the original root terminal.
Provisioning applies SSH hardening, UFW, fail2ban, swap and automatic security
updates. Keep the original session open until a new admin login works afterward.

## 3. Install the web stack

Continue in the **admin** SSH session:

```sh
sudo chown -R admin:admin /opt/infra-scripts
sudo chmod -R a+rX,go-w /opt/infra-scripts
cd /opt/infra-scripts

sudo ./scripts/install-infra.sh
sudo ./scripts/install-nginx.sh
sudo ./scripts/install-php.sh 8.4
sudo ./scripts/install-mysql.sh
sudo ./scripts/install-nodejs.sh
```

The PHP installer includes Composer and OPcache. New installs do not request Xdebug.
For a private scripts repository, configure `admin`'s own repository SSH access
before future pulls; root's SSH configuration is not inherited.

## 4. Create the Laravel site and clone your GitHub app

As **admin**, from `/opt/infra-scripts`:

```sh
sudo ./scripts/laravel.sh example.com example_com example-org/website 8.4 direct
```

Add the printed public key to the **application repository → Settings → Deploy
keys**, with write access unchecked. Then type `continue`. When SSH asks, compare
the host fingerprint with [GitHub's published fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).

This creates the Linux user, nginx site, PHP-FPM pool and database, and clones
the app into `/srv/www/example.com`. Dependencies and `.env` come next.

**Start with `laravel.sh`; do not create the site with `site.sh` first.**
The bootstrap requires fresh resources. Subsequent deployments use step 6.

Add any aliases now; omit names you do not need:

```sh
sudo ./scripts/site.sh example.com \
  --alias www.example.com \
  --alias office.example.com
```

## 5. Configure the application

As **admin**, read the generated credentials, then switch to the site user:

```sh
sudo cat /root/database-example_com.txt
sudo -iu example_com
cd /srv/www/example.com
umask 027

cp .env.example .env
chmod 600 .env
nano .env
```

Set these values, plus the app's mail, storage and other service credentials:

```dotenv
APP_ENV=production
APP_DEBUG=false
APP_URL=https://example.com
APP_KEY=YOUR_APPLICATION_KEY

DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=example_com
DB_USERNAME=example_com_user
DB_PASSWORD="YOUR_GENERATED_DATABASE_PASSWORD"
```

**Existing production app:** preserve its original `APP_KEY` and restore its
database and uploads before step 6. Follow the [database transfer guide](mysql-server-transfer.md).
Changing the key prevents decryption of existing encrypted data.
[Laravel encryption](https://laravel.com/docs/13.x/encryption#configuration)

**Fresh app:** for Laravel's default AES-256-CBC cipher, generate a key without
needing installed dependencies, then paste the whole output into `APP_KEY`:

```sh
php8.4 -r 'echo "base64:" . base64_encode(random_bytes(32)) . PHP_EOL;'
```

If the app supports running without Redis or background jobs, a simple starting
configuration is `SESSION_DRIVER=file`, `CACHE_STORE=file` and
`QUEUE_CONNECTION=sync`. Otherwise install/configure its required services first.

## 6. Install dependencies, build and initialize

Still as **example_com**, in `/srv/www/example.com`:

```sh
chmod -R u+rwX storage bootstrap/cache
git status --short

bash /opt/infra-scripts/scripts/deploy-laravel.sh \
  /srv/www/example.com main 8.4 --migrate

php8.4 artisan storage:link
chmod -R g+rX public storage/app/public
chmod g+x storage storage/app
```

`git status --short` must be empty before deploying. Fix ignore rules in the app
repository, commit/push them and pull them as the site user if needed.

The deployment script fetches the branch, installs Composer/npm dependencies,
builds assets, runs migrations with `--migrate`, and caches Laravel configuration.
For a restored database, review pending migrations first; omit `--migrate` when
no schema changes should run. Skip `storage:link` if the link already exists.

Run Git, builds and Artisan as the **site user**. Laravel needs writable
`storage` and `bootstrap/cache` directories.
[Laravel deployment](https://laravel.com/docs/13.x/deployment#directory-permissions)

Return to **admin**:

```sh
exit
cd /opt/infra-scripts
```

## 7. Point DNS and enable HTTPS

Point the primary domain and every alias at `SERVER_IP`. Only publish AAAA records
after configuring and testing IPv6; generated site listeners initially use IPv4.
Once DNS resolves here and ports 80/443 are reachable:

```sh
sudo ./scripts/https.sh example.com you@example.com
sudo certbot renew --dry-run
```

The certificate automatically includes the configured aliases.

To redirect `www` to the primary domain, edit:

```sh
sudo nano /etc/nginx/sites-available/example.com
```

Add this near the top of **both HTTP and HTTPS server blocks**, before other
redirects or locations. Replace an existing `www` redirect rather than duplicating it:

```nginx
if ($host = www.example.com) {
    return 301 https://example.com$request_uri;
}
```

```sh
sudo nginx -t && sudo systemctl reload nginx
```

Keep `www` in the certificate. Recheck custom redirects after rerunning Certbot's
nginx configuration commands.

## 8. Enable web performance settings

As **admin**, from `/opt/infra-scripts`:

```sh
sudo ./scripts/install-nginx-brotli.sh
sudo ./scripts/web-performance.sh 8.4 example.com
```

Enables HTTP/2, Brotli, static asset caching and FPM OPcache tuning. HTTP/2 and
compression apply globally; PHP tuning affects all PHP 8.4 pools.

## 9. Enable background tasks if the app needs them

For Laravel's scheduler:

```sh
sudo apt-get install -y cron
sudo systemctl enable --now cron
sudo ./scripts/laravel-scheduler.sh example_com /srv/www/example.com 8.4
```

For background queues, configure the app's queue connection and any required
Redis service first. Then, for a connection named `redis`:

```sh
sudo ./scripts/install-supervisor.sh
sudo ./scripts/laravel-worker.sh example_com /srv/www/example.com 8.4 redis \
  --processes 2 --queue high,default
```

Use the app's actual connection/queues. For Horizon, follow its process-manager
setup instead. See [queue workers](laravel-workers.md).

## 10. Verify and prepare ongoing operation

As **admin**:

```sh
sudo ./scripts/doctor.sh
sudo ./scripts/status.sh

curl --http2 --resolve example.com:443:127.0.0.1 \
  -sS -o /dev/null -w 'HTTP version: %{http_version}\nStatus: %{http_code}\n' \
  https://example.com

curl -I 'https://www.example.com/about'
```

Expect HTTP version `2`, the app's expected status, and a `301` from `www` to
`https://example.com/about`. Test login, database pages, uploads, mail and required
jobs/schedules through the public website too.

Before accepting production traffic, schedule off-server backups of the database,
`.env` and persistent uploads; test restoring them. Set up uptime/error monitoring
and disk alerts. Provisioning's security updates do not automatically cover every
third-party package repository; review those updates separately.

For later manual deployments, switch to the site user and repeat the deployment
command in step 6. Add `--queue-restart` for Supervisor workers or
`--horizon-terminate` for Horizon. Deployments update files in place; they do not
provide atomic releases or automatic rollback.

For automatic GitHub deployments, follow [push-to-deploy](push-to-deploy.md): use
a separate Actions-to-server key and put the workflow in the **app repository**.
Update infrastructure scripts by committing/pushing changes, then pulling the
committed version into `/opt/infra-scripts`.

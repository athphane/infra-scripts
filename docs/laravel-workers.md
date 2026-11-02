# Laravel queue workers with Supervisor

These optional scripts configure Ubuntu's Supervisor to keep Laravel
`queue:work` processes running as an isolated site user. Run them separately from
the Laravel bootstrap, migration and stack setup. The scheduler remains separate:
use [laravel-scheduler.sh](scripts.md#laravel-schedulersh) for its user crontab.

Before starting, configure the application's queue connection and install its
Composer dependencies. Ensure the queue backend is available and its required
tables/extensions exist. On a migrated site, inspect existing Supervisor groups,
systemd workers and Horizon so you don't unintentionally add duplicate consumers.
These scripts do not stop workers managed elsewhere or change application config.

## Install Supervisor

From your administrator's full server checkout:

```sh
cd ~/infra-scripts
sudo ./scripts/install-supervisor.sh
```

Installs Ubuntu's `supervisor` package using configured APT repositories, enables
and starts the packaged daemon, and checks its control connection. Existing
configuration is preserved. Package upgrades may restart existing workers through
package-maintainer scripts; use an appropriate maintenance window for upgrades.

## Create a worker group

```sh
sudo ./scripts/laravel-worker.sh example_com /srv/www/example.com 8.4 redis \
  --processes 2 --queue high,default
```

Arguments are `USER APP_PATH PHP_VERSION CONNECTION`. Use a non-root site user
with a home directory, an absolute app path, the installed PHP major.minor, and a
connection name defined in `config/queue.php`. Paths accept letters, digits,
slashes, dots, underscores and hyphens. The script uses `/usr/bin/phpVERSION`
explicitly and requires its `pcntl` and `posix` extensions.

This example creates two processes in group `infra-laravel-example_com-default`.
They process `high` before `default`. Without `--queue`, Laravel uses the selected
connection's configured default queue. Starting the group processes real jobs.
The script bootstraps Laravel as the site user during preflight, reading its
effective settings including cached configuration; it does not reserve jobs then.

| Option | Default | Purpose |
| --- | --- | --- |
| `--name NAME` | `default` | Unique group name within the site user; lowercase letters, digits, underscores, starting with a letter, max 31 |
| `--queue QUEUES` | Connection's default | Ordered comma-separated queue names; Redis cluster hash tags such as `{default}` are accepted |
| `--processes N` | `1` | Concurrent worker processes |
| `--timeout SECONDS` | `60` | Worker job execution timeout |
| `--stopwaitsecs SECONDS` | `3600` | Supervisor's grace period before forced termination |
| `--tries N` | `3` | Maximum attempts unless overridden by the job; `0` allows unlimited attempts |
| `--sleep SECONDS` | `3` | Delay when no jobs are available; `0` is allowed |
| `--backoff SECONDS` | `0` | Delay before retrying a failed job unless the job overrides it |
| `--max-time SECONDS` | `3600` | Worker lifetime before Laravel exits and Supervisor restarts it |
| `--memory MB` | `128` | Laravel's worker memory threshold; not an OS resource limit |
| `--visibility-timeout SECONDS` | Required for SQS | Actual AWS SQS queue visibility timeout; no AWS settings are changed |

Numeric options accept up to nine digits. Process count, timeout, stopwaitsecs,
max-time, memory and SQS visibility timeout must be positive.

Supported drivers are `database`, `redis`, `beanstalkd` and `sqs`. A connection
name can differ from its driver. Synchronous, deferred, failover and custom
drivers need separate configuration. Redis `block_for=0` is refused because it
can block signal handling indefinitely; use a finite blocking interval or null.

## Choose timeouts for your jobs

The script requires `--timeout` to be at least five seconds shorter than the
effective connection's `retry_after`. For SQS it checks your supplied visibility
timeout instead; confirm that value against AWS. It also requires
`stopwaitsecs > timeout`.

Set `stopwaitsecs` above your longest job's duration. Review job-level `$timeout`,
attempts and backoff overrides too: a job-specific timeout must remain below
`retry_after` / SQS visibility timeout. The preflight does not scan job classes or
change backend settings. Configure HTTP/socket timeouts inside jobs as well.
Laravel's `--memory` and `--max-time` checks occur between jobs and are not hard
limits that interrupt a job.

For a connection configured with `retry_after=330` and jobs taking under 300s:

```sh
sudo ./scripts/laravel-worker.sh example_com /srv/www/example.com 8.4 redis \
  --timeout 300 --stopwaitsecs 3600 --processes 2
```

To give emails an independent process pool, use another name:

```sh
sudo ./scripts/laravel-worker.sh example_com /srv/www/example.com 8.4 redis \
  --name emails --queue emails --processes 2 --backoff 10
```

## Updates, logs and deployments

Configuration lives at `/etc/supervisor/conf.d/infra-laravel-USER-NAME.conf`.
Reruns replace the script's marked file, preserving other groups. An unmarked
file or symlink at that path is refused. Identical configuration is left intact;
repeat the complete desired command because omitted options revert to defaults.
Changed configurations get mode-600 backups in `/var/lib/infra-scripts/backups/`.

The script uses an explicit Supervisor config path, `reread`, then
`update GROUP`. It does not restart the daemon or update other groups. A changed
group is gracefully stopped and replaced, with `stopasgroup` and `killasgroup`
covering child processes. Configuration rejected by `reread` is restored; later
apply/startup failures retain configuration and backups for diagnosis. Completed
jobs cannot be undone by restoring configuration.

`autostart=true` starts workers when Supervisor starts, and `autorestart=true`
also restarts workers after successful exits such as `queue:restart` or
`--max-time`. Rerunning setup does not resume an intentionally stopped unchanged
group: its health check fails and leaves it stopped. Start it explicitly when
ready. A healthy result verifies the expected process count is `RUNNING`; it
does not prove application jobs succeed or queue connectivity stays healthy.

Each process gets a distinct log under the root-only directory
`/var/log/supervisor/infra-laravel-USER-NAME/`. Supervisor combines stdout/stderr,
rotates each log at 10 MB and keeps five backups. Application logs still follow
Laravel's logging configuration.

```sh
sudo supervisorctl -c /etc/supervisor/supervisord.conf status 'infra-laravel-example_com-default:*'
sudo supervisorctl -c /etc/supervisor/supervisord.conf tail -f infra-laravel-example_com-default:infra-laravel-example_com-default_00
sudo supervisorctl -c /etc/supervisor/supervisord.conf stop 'infra-laravel-example_com-default:*'
sudo supervisorctl -c /etc/supervisor/supervisord.conf start 'infra-laravel-example_com-default:*'
```

Workers keep application code in memory. After deploying app code, signal a
graceful restart as the site user, using the app's working directory:

```sh
sudo -iu example_com
cd /srv/www/example.com
/usr/bin/php8.4 artisan queue:restart
```

The signal uses Laravel's cache; the deployment command and workers must share
the same cache configuration, and worker restart polling must remain enabled.
This restarts the app's workers, including its other groups. It does not alter
Supervisor configuration. For removal, stop the target group, remove only its
managed `.conf`, then run `reread` and `update GROUP`; retain logs/backups as needed.

References: [Laravel queues](https://laravel.com/framework/docs/13.x/queues#supervisor-configuration),
[Supervisor configuration](https://supervisord.org/configuration.html),
[Supervisor control commands](https://supervisord.org/running.html#supervisorctl-actions).

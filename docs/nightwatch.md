# Laravel Nightwatch

Install Supervisor on the server and include `laravel/nightwatch` in the
application's production dependencies. Set the environment's `NIGHTWATCH_TOKEN`
in the application and refresh any stale Laravel configuration cache. Retire
any manually configured agent for this application before installing a managed
one. Each site needs its own Linux account.

Run `sudo infra`, highlight the Laravel site, press **o**, then choose
**Manage site → Install Nightwatch**. Review the site, user and PHP version
before confirming. The installer starts one agent under the site account.
It checks the local connection with `artisan nightwatch:status`. Confirm
event delivery separately in the Nightwatch dashboard.

Reopen the site with **o** for **Nightwatch connectivity** and **Nightwatch
log**. Use **Manage site** to start, stop or restart the agent. Press **Enter**
on the dashboard to see the Supervisor state and local endpoint.

The same actions are available from a terminal with confirmation.

```bash
sudo infra manage nightwatch-install example.com
sudo infra manage nightwatch-stop example.com
sudo infra manage nightwatch-start example.com
sudo infra manage nightwatch-restart example.com
```

For a remote site, use `infra remote web-01 nightwatch-install example.com`.
Keep the workstation and server on matching versions.

## Ports and restarts

The installer honors an available `NIGHTWATCH_INGEST_URI` on 127.0.0.1.
If the implicit default port 2407 is busy or reserved by another managed
agent, it appends a free port from 2408–2507 to the application’s `.env`.
It rebuilds an existing standard configuration cache and checks that Laravel
uses the chosen endpoint. Explicit conflicting settings require manual
correction. Restart existing long-running application workers after an
endpoint change so they pick up the new value.

Supervisor starts the agent at boot and restarts it after an unexpected exit.
Successful deployments request a restart of a running managed agent under
the site account. A stopped agent stays stopped during deployment. Start it
before switching PHP versions so the switch can verify it recovers.

If installation fails, check the application environment for an added endpoint.
After Supervisor accepts the configuration, the installer keeps it for
diagnosis. For a site owned by `app`, inspect
`/etc/supervisor/conf.d/infra-nightwatch-app.conf` and
`/var/log/supervisor/infra-nightwatch-app.log`. Correct the cause and use
**Restart Nightwatch**. The installer refuses to overwrite existing files.

# Small server scripts

Bash scripts for provisioning a fresh Ubuntu server with systemd and managing
nginx, PHP, databases, rootless Docker, sites and HTTPS. Cloud servers, DNS,
provider firewalls and tunnels are managed manually.

[Infra CLI usage guide](docs/workstation.md) · [Download the illustrated PDF](docs/workstation.pdf)

From a full checkout on the server:

```sh
sudo ./scripts/provision.sh GITHUB_USER LOGIN_USER --web --security-updates
sudo ./scripts/install-nginx.sh
sudo ./scripts/install-php.sh 8.4
sudo ./scripts/install-mysql.sh
```

Provisioning pauses for a second SSH login and sudo check. Keep the original
session open. Start with [root login → production Laravel site](docs/production-laravel.md)
for the complete sequence, or the [new-server guide](docs/new-server.md) for provisioning details.

To install the interactive dashboard on an existing Ubuntu server, run these
commands from a trusted checkout that will stay in place.

```sh
sudo ./scripts/install-infra.sh
sudo infra
```

On your Linux workstation, run the picker without sudo. Replace `web-a` with
a verified SSH alias for a server with the dashboard installed.

```sh
./scripts/infra.sh servers add web-01 web-a --group production
./scripts/infra.sh
```

- [Provision a fresh Ubuntu VPS from your workstation](docs/workstation.md#provision-a-fresh-ubuntu-vps)
- [Workstation setup, screenshots and cross-server reports](docs/workstation.md)
- [Fleet versions, configuration drift and dashboard updates](docs/workstation.md#fleet-maintenance)
- [Interactive server management and inventory](docs/scripts.md#infrash)
- [Scheduler history, backup ages, configuration changes and SSH fleet reports](docs/scripts.md#monitoring)
- [Laravel deployment](docs/laravel-deployment.md)
- [Push-to-deploy with GitHub Actions](docs/push-to-deploy.md)
- [Laravel queue workers with Supervisor](docs/laravel-workers.md)
- [Laravel server migration](docs/laravel-migration.md)
- [Databases](docs/databases.md) and [MySQL server transfer](docs/mysql-server-transfer.md)
- [Rootless Docker](docs/docker.md)
- [Operations, health checks and run history](docs/operations.md)
- [All scripts and tests](docs/scripts.md)
- [Documentation and previous Q&A](docs/README.md)

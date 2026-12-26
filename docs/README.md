# Infrastructure scripts documentation

Start with the guide for the task you want to perform. Commands assume a full
repository checkout, with scripts in `scripts/`, unless a guide explicitly says
it is using a scripts-only copy.

Domains, accounts and repository owners in examples are placeholders, such as
`example.com`, `admin` and `example-org`. Substitute your own values, including
in the historical Q&A, where personal environment details have been anonymized.

## Practical guides

[Infra CLI usage guide](workstation.md) · [Download the illustrated PDF](workstation.pdf)

- [Root login → production Laravel site](production-laravel.md): one ordered guide from a fresh server through deployment, aliases, HTTPS, performance settings and verification.
- [Set up a new Ubuntu server](new-server.md): private-repository access, provisioning, second-login verification, stack installation and next steps.
- [Manage servers from your workstation](workstation.md) covers [dashboard shortcuts](workstation.md#live-dashboard), [server registration](workstation.md#register-and-open-a-server), [site inspection](workstation.md#inspect-a-site) and [fleet reports](workstation.md#check-several-servers).
- [Deploy a Laravel application](laravel-deployment.md): an example deployment, deploy keys, environment, dependencies, ownership, uploads and HTTPS.
- [Push-to-deploy with GitHub Actions](push-to-deploy.md): per-site SSH keys, reusable workflow, in-place deployments, limited sudo access for PHP-FPM restarts and optional migrations/worker restarts.
- [Laravel queue workers with Supervisor](laravel-workers.md): optional installation, isolated users, concurrency, timeouts, logging and deployment restarts.
- [Migrate an existing Laravel site](laravel-migration.md): private export/import bundles, dedicated user/FPM provisioning, environment and database transfer, staging checks and cutover.
- [Install and manage local databases](databases.md): MySQL 8.4, upgrades, generated credentials, PostgreSQL, Redis and Valkey.
- [Transfer a MySQL database between servers](mysql-server-transfer.md): the original guide, including SSH transfer keys, backup/restore and cutover.
- [Install rootless Docker behind host nginx](docker.md): prerequisites, user daemon, loopback ports and verification.
- [Shared Gotenberg with rootless Docker](shared-gotenberg.md): administrator ownership, shared Compose configuration, operation and rollback.
- [Operations and troubleshooting](operations.md): run history, health, PHP/Composer/NGINX issues, SSH bans, permissions and repository access.
- [Every script and test](scripts.md): arguments, prerequisites, effects, files, reruns, failure behavior, shared libraries and test coverage.

## Previous questions and answers

Reviewed all 14 previous threads returned by this project's thread listing,
including settled threads, and captured all 77 user questions/requests available
in their message histories. These pages preserve the final answer associated
with each request; routine intermediate progress messages are omitted.
Consecutive user clarifications are kept together. Large diagnostic pastes are
summarized explicitly; historical attachments are not reproduced.

The records include implementation requests and commit/push requests as well as
operational questions. They describe what was answered at the time. Prefer the
practical guides above for current commands: older answers predate MySQL 8.4,
database username suffixes, or the current PHP flags.

- [Create Readable Code Style Guidelines](q-and-a/create-readable-code-style-guidelines.md)
- [Simplify Infrastructure Scripts](q-and-a/simplify-infrastructure-scripts.md)
- [Update Scripts to Follow AGENTS.md](q-and-a/update-scripts-to-follow-agents-md.md)
- [Check Files Against Formatting Guidelines](q-and-a/check-files-against-formatting-guidelines.md)
- [Track Script Runs Per System](q-and-a/track-script-runs-per-system.md)
- [Server IPv6 Reliability Tradeoffs](q-and-a/server-ipv6-reliability-tradeoffs.md)
- [Push Repository to Gitea](q-and-a/push-repository-to-gitea.md)
- [PHP Install Repository Notice](q-and-a/php-install-repository-notice.md)
- [PHP 8.4 Composer Deprecation Warnings](q-and-a/php-8-4-composer-deprecation-warnings.md)
- [Check VM Network Interface Renaming](q-and-a/check-vm-network-interface-renaming.md)
- [Diagnose PHP 8.4 Installer Hang](q-and-a/diagnose-php-8-4-installer-hang.md)
- [Upgrade NGINX to a Supported Release](q-and-a/upgrade-nginx-to-a-supported-release.md)
- [Install MySQL 8.4](q-and-a/install-mysql-8-4.md)
- [Starting Work on a New Server](q-and-a/starting-work-on-a-new-server.md)

## Scope and evidence

Documentation was checked against the current working-tree scripts and existing
README, including the already-present MySQL transfer script and guide. Thread
dates are UTC; the review was performed on 2026-10-31 in the local timezone.
Historical tests and server observations are labelled in the Q&A records; they
are not new live-server verification.

The project targets Ubuntu/systemd servers. This documentation task did not
install software, change a server, execute migrations or verify current external
repository support. Existing project caveats about full Ubuntu VM testing,
external Docker/UFW validation and live database migrations still apply.

Maintain these guides when changing command behavior. Keep the historical Q&A
as a record, and annotate superseded instructions rather than silently treating
an old answer as current behavior.

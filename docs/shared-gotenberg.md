# Shared Gotenberg with rootless Docker

Run Gotenberg as a shared service under an administrator's rootless Docker
daemon, independently of application checkouts and deployments. Applications on
the same server connect through `http://127.0.0.1:3000`.

These examples use administrator `admin` and, for migration, an existing service
owned by site user `app` with container `app-gotenberg-1`. Replace those names
with your own. Install rootless Docker for the selected administrator using the
[Docker guide](docker.md) before creating the shared service.

## Ownership and configuration

- Daemon owner: `admin`; resolve its UID with `id -u admin`.
- Docker context: `rootless`, socket `/run/user/ADMIN_UID/docker.sock`, where
  `ADMIN_UID` is the account's numeric UID.
- Compose file: `/home/admin/.config/shared-services/gotenberg/compose.yaml`.
- Compose project: `shared`; container: `gotenberg`.
- Restart policy: `unless-stopped`. The Docker user service is enabled and
  `admin` has lingering enabled so it starts without an interactive login.
- Only `127.0.0.1:3000` is published; the Docker API is not exposed over TCP.

Create `~/.config/shared-services/gotenberg/compose.yaml` as the administrator,
outside the infrastructure and application checkouts:

```yaml
name: shared
services:
  gotenberg:
    image: gotenberg/gotenberg:8.34.0
    pull_policy: never
    container_name: gotenberg
    restart: unless-stopped
    ports:
      - "127.0.0.1:3000:3000"
```

The image version above is an example pin. For a new installation, select and
pull the version you intend to run before starting Compose. For a migration,
reuse the original image with Docker's `image save`/`image load` and set the
Compose tag to match it. `pull_policy: never` requires that image to be present
locally and prevents an implicit pull or upgrade.

## Operate as admin

```sh
docker context use rootless
docker ps
docker logs --tail 100 gotenberg
docker compose -f ~/.config/shared-services/gotenberg/compose.yaml ps
curl --fail http://127.0.0.1:3000/health
systemctl --user status docker --no-pager
```

Restart or recreate it from the shared configuration:

```sh
docker compose -f ~/.config/shared-services/gotenberg/compose.yaml up -d
docker compose -f ~/.config/shared-services/gotenberg/compose.yaml restart gotenberg
```

Every application using this endpoint depends on the shared service. A stop or
restart affects PDF and screenshot conversion for all of them. Application
deployments should use this endpoint rather than starting their own instance.

## Migration and rollback

When moving an existing service, retain the original container and its Docker
data for rollback. Record its owner, container name, image ID, restart policy,
Compose configuration and Docker service state before making changes. Save the
metadata and configuration outside the checkouts, for example under
`~/.config/shared-services/gotenberg/migration-backup/`.

Before switching, copy the exact image with Docker's `image save`/`image load`,
then run a temporary instance on another loopback port. Check `/health` and an
actual Chromium HTML-to-PDF conversion before stopping the old container.
Retry transient connection failures during startup: the rootless port forwarder
can accept a connection before the Gotenberg HTTP server is ready. For example,
use `curl --fail --retry 15 --retry-all-errors --retry-delay 1 --max-time 5`
against `/health` while waiting for readiness.

The example configuration has no mounted volumes. Inspect the original container
for volumes or other settings that also need transferring. After successful
checks, stop the original container and start the shared instance on port 3000.
Disable the old owner's Docker service only if no other workloads need it, and
remove any obsolete administrator-access context/drop-in separately.

If rollback is needed, run as `admin`. The following example assumes the old
owner's Docker service was enabled before migration; restore the recorded state
for your setup. Stop the new instance before releasing the original onto port
3000:

```sh
docker --context rootless compose \
  -f ~/.config/shared-services/gotenberg/compose.yaml stop gotenberg

old_owner=app
old_owner_uid=$(id -u "$old_owner")

sudo -u "$old_owner" env XDG_RUNTIME_DIR="/run/user/$old_owner_uid" \
  DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$old_owner_uid/bus" \
  systemctl --user enable --now docker.service
sudo -u "$old_owner" docker \
  --host "unix:///run/user/$old_owner_uid/docker.sock" start app-gotenberg-1
curl --fail http://127.0.0.1:3000/health
```

The rollback leaves the new shared instance stopped. Resume forward migration
only after stopping the original again so the two do not compete for port 3000.

## Verification

- Compare the imported image ID with the original.
- Check `/health` and convert a sample HTML document to PDF before and after
  switching the endpoint.
- Check access from each application's account or runtime.
- Confirm the old container is stopped and only the intended instance serves
  port 3000.
- Inspect Docker's user-service and lingering settings, then verify startup
  after a planned reboot.
- Keep rollback files until the shared service has passed these checks.

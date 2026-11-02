# Shared Gotenberg on athfan-main

Gotenberg serves both profile.mv and whatthefood.mv through
`http://127.0.0.1:3000`. Run it under the main `athphane` account's rootless
Docker daemon, independently of either application's checkout or deployment.

## Ownership and configuration

- Daemon owner: `athphane`, UID 1000.
- Docker context: `rootless`, socket `/run/user/1000/docker.sock`.
- Compose file: `/home/athphane/.config/shared-services/gotenberg/compose.yaml`.
- Compose project: `shared`; container: `gotenberg`.
- Restart policy: `unless-stopped`. The Docker user service is enabled and
  `athphane` has lingering enabled so it starts without an interactive login.
- Only `127.0.0.1:3000` is published; the Docker API is not exposed over TCP.

The generated Compose configuration lives outside the infrastructure and
application checkouts:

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

The migration reuses the original image, locally tagged as `8.34.0`, with ID
`sha256:67097317623a503ba2a6a7e9ae8db6929a1f7e1bbd88077bacf2d325fbdab923`.
It does not pull or upgrade Gotenberg. `pull_policy: never` requires that imported
image to be present; loading the saved image and restoring its local tag is
necessary when rebuilding this setup on another host.

## Operate as athphane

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

Both applications depend on this service. A stop or restart affects PDF and
screenshot conversion for both. Application deployments should use this
endpoint rather than starting the former ProfileMV Compose service.

## Migration and rollback

The original `profilemv-gotenberg-1` container is retained, stopped, in
`profile_mv`'s Docker data. That user's Docker service is disabled and stopped
after cutover. The former administrator-access context/drop-in are removed;
normal Docker commands now address `athphane`'s own daemon.

Before switching, copy the exact image with Docker's `image save`/`image load`,
then run a temporary instance on another loopback port. Check `/health` and an
actual Chromium HTML-to-PDF conversion before stopping the old container.
Retry transient connection failures during startup: the rootless port forwarder
can accept a connection before the Gotenberg HTTP server is ready. For example,
use `curl --fail --retry 15 --retry-all-errors --retry-delay 1 --max-time 5`
against `/health` while waiting for readiness.
The service has no mounted volumes to transfer. Original container metadata and
Compose configuration are saved under
`/home/athphane/.config/shared-services/gotenberg/migration-20261102/`.

If rollback is needed, run as athphane. Stop the new instance before releasing
the original onto port 3000:

```sh
docker --context rootless compose \
  -f ~/.config/shared-services/gotenberg/compose.yaml stop gotenberg
sudo -u profile_mv env XDG_RUNTIME_DIR=/run/user/1002 \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1002/bus \
  systemctl --user enable --now docker.service
sudo -u profile_mv docker --host unix:///run/user/1002/docker.sock \
  start profilemv-gotenberg-1
curl --fail http://127.0.0.1:3000/health
```

The rollback leaves the new shared instance stopped. Resume forward migration
only after stopping the original again so the two do not compete for port 3000.

## Verification

The migration completed on 2026-11-02. The imported image ID matched the original.
Chromium HTML-to-PDF conversion produced a valid one-page PDF before and after
the switch, and both site accounts received a healthy `/health` response on the
shared endpoint. Process inspection showed only `athphane`'s Docker daemon
running. A transient startup check failure exercised rollback to the original
container before the successful retry. Boot configuration was inspected; no
server reboot was performed.

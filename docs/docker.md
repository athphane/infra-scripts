# Install rootless Docker behind host nginx

Use this for ordinary application containers on a provisioned Ubuntu/systemd
server, with a normal administrator such as `admin`. Run installer commands from
a full repository checkout. It is not an automatic migration from rootful Docker.

## 1. Check prerequisites

Provision the account/firewall first. The user needs a home and at least one
non-overlapping range of 65536 IDs in each of `/etc/subuid` and `/etc/subgid`.
Provision-created users normally receive these from useradd. UFW must be active
with `IPV6=yes` in `/etc/default/ufw`.

```sh
sudo ufw status verbose
grep '^admin:' /etc/subuid /etc/subgid
```

The installer refuses conflicting distro Docker/containerd/runc packages, an active
system Docker service/socket, and other Docker APT definitions. Review existing
workloads and data before changing those; do not remove a working rootful install
just to bypass a guard.

## 2. Install for the selected user

```sh
sudo ./scripts/install-docker.sh admin
```

It adds Docker's official HTTPS APT source, masks system Docker service/socket
before package installation, and installs Engine/rootless extras, Compose, Buildx
and supporting tools. It enables user lingering so the user service survives
logout, configures the daemon and selects/verifies the rootless context.

Daemon configuration is `~/.config/docker/daemon.json`, data is
`~/.local/share/docker`, and the socket is `/run/user/UID/docker.sock`.
Configuration merges preserve other settings and back up an existing file.
Reruns can upgrade packages/restart the user's daemon, interrupting containers.
Failures leave completed changes and masks in place, with no rootful fallback.

## 3. Operate Docker without sudo

Log in as the selected user:

```sh
docker context show
docker --context rootless info
docker compose version
docker buildx version
systemctl --user status docker
```

Do not add the user to the privileged docker group or run these app containers
with `sudo docker`. Other users have separate contexts/storage.

### Give the main administrator access

If Docker was installed for a site account such as `profile_mv`, give your main
account access to that existing daemon without moving or restarting containers:

```sh
sudo ./scripts/docker-access.sh profile_mv athphane --use
# As athphane, without sudo:
docker ps
docker ps -a
docker context ls
```

Requires the `acl` package (`sudo apt-get install acl` if missing). The script
creates `rootless-profile_mv` in athphane's Docker configuration and `--use`
selects it. Omit `--use` to preserve the current selection. Repeat for each other
Docker owner, then use `docker --context rootless-OWNER ps -a` to inspect one.
Docker does not combine multiple daemons into one `docker ps` listing.

Named ACLs grant only that administrator traversal of the owner's runtime
directory and read/write access to its Docker socket. A per-administrator
`docker.service` drop-in reapplies them when Docker starts, including after a
reboot. This is full control of that owner's Docker daemon, including containers
and mounts accessible to the owner; grant it only to trusted administrators.
Unrelated users receive no access. The daemon remains owned by the site account.

To revoke access, remove the owner's
`~/.config/systemd/user/docker.service.d/90-infra-admin-ADMIN.conf`, reload that
user's systemd manager, and run `setfacl -x u:ADMIN_UID` on both
`/run/user/OWNER_UID/docker.sock` and `/run/user/OWNER_UID` as the owner or root.
Remove the administrator's context with `docker context rm rootless-OWNER`
after switching away from it if selected. Removing a context alone does not
revoke socket access.

### Shared services belong to the shared-service owner

For a container used by several applications, install rootless Docker for the
main administrator and keep its Compose configuration outside application
checkouts. Each application connects to the shared loopback endpoint. Moving
an existing service between owners requires recreating the container in the
new daemon; permissions and contexts alone do not transfer ownership. See the
[athfan-main shared Gotenberg runbook](shared-gotenberg.md) for the deployed
configuration and rollback procedure.

## 4. Bind application ports explicitly to loopback

For an app listening on port 3000 inside a container, use this Compose mapping:

```yaml
ports:
  - '127.0.0.1:3000:3000'
```

New bridge networks also receive loopback publishing defaults. Existing networks
and explicitly requested public bindings are unaffected. Ports below 1024 are not
enabled; host nginx handles public HTTP/HTTPS:

```sh
sudo ./scripts/site.sh app.example.com app proxy direct http://127.0.0.1:3000
sudo ./scripts/https.sh app.example.com YOUR_EMAIL
```

Run these as the administrator after the app is already running and DNS is ready.
Proxy mode treats `app` as a label; it creates no Linux account, container or
background app service. The example hostname must be a fresh nginx site.

Rootless forwarding uses host listeners instead of rootful Docker's host DNAT
path, which is the reason it was selected for UFW-managed servers. The installer
verifies rootless mode, not external firewall reachability. Test your intended
allowed/blocked ports from another machine. Client IP visibility, privileged
workloads, storage on NFS and cgroup resource controls have rootless limitations.
No kernel/AppArmor relaxation or low-port capability is applied.

## 5. Inspect health and logs

```sh
sudo ./scripts/doctor.sh --docker-user admin
sudo ./scripts/status.sh
# As admin:
journalctl --user -u docker --since '30 minutes ago'
```

`setup.sh docker` is a separate legacy rootful installer using Ubuntu packages.
It does not enforce loopback publishing and rootful published ports can bypass
UFW. Use `install-docker.sh USER` for the workflow described here.

References: [Docker rootless mode](https://docs.docker.com/engine/security/rootless/)
and [rootless limitations](https://docs.docker.com/engine/security/rootless/troubleshoot/).

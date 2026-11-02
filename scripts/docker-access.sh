#!/usr/bin/env bash
# Grant ADMIN access to an existing OWNER's rootless Docker daemon.
# Usage: sudo ./docker-access.sh OWNER ADMIN [--use]
# Requires root, systemd, Docker CLI, jq and acl (setfacl). Both users must be
# normal local accounts. OWNER's docker.service must already be running and use
# Type=notify, as installed by install-docker.sh. No packages are installed.
#
# Grants only runtime-directory traversal and socket read/write to ADMIN using
# named ACLs. Writes a per-admin user-service drop-in to restore those ACLs on
# future daemon starts; reloads systemd without restarting Docker or containers.
# Creates ADMIN's rootless-OWNER context, refusing an existing different endpoint.
# --use also selects that context; otherwise the current selection is preserved.
# Socket access grants full control of OWNER's containers and access available
# to OWNER through Docker mounts. Only grant this to trusted administrators.
# Other users remain isolated. Contexts address one daemon at a time.
# Generated config/backups live under the users' homes, outside this checkout.
# Reruns are safe; failures retain completed ACL/config/context changes.

source "$(dirname "$0")/common.sh"

[[ $# == 2 || ( $# == 3 && $3 == --use ) ]] ||
  fail 'Usage: docker-access.sh OWNER ADMIN [--use]'

owner=$1
admin=$2
validate_name "$owner"
validate_name "$admin"
require_root

[[ $owner != root && $admin != root && $owner != "$admin" ]] ||
  fail 'Choose distinct non-root Docker owner and administrator accounts.'

for account in "$owner" "$admin"; do
  account_record=$(getent -s files passwd "$account") || fail "Local account $account is missing."
  IFS=: read -r _ _ account_uid _ _ account_home _ <<< "$account_record"

  [[ $account_uid -ge 1000 && $account_uid -lt 65534 ]] ||
    fail "$account must be a normal non-system account."
  [[ -d $account_home && $(stat -c '%u' "$account_home") == "$account_uid" ]] ||
    fail "$account must own its home directory."
done

for executable in docker jq setfacl; do
  command -v "$executable" >/dev/null || fail "Install $executable before granting Docker access."
done

owner_uid=$(id -u "$owner")
admin_uid=$(id -u "$admin")
runtime_directory=/run/user/$owner_uid
endpoint=unix://$runtime_directory/docker.sock
context=rootless-$owner

[[ -S $runtime_directory/docker.sock ]] || fail "$owner has no running Docker socket."

as_account() {
  local account=$1 home_directory uid
  shift

  home_directory=$(getent -s files passwd "$account" | cut -d: -f6)
  uid=$(id -u "$account")

  runuser -u "$account" -- env -i \
    HOME="$home_directory" USER="$account" LOGNAME="$account" \
    PATH=/usr/local/bin:/usr/bin:/bin \
    XDG_RUNTIME_DIR="/run/user/$uid" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
    "$@"
}

# Validate the target and any existing context before changing permissions.
as_account "$owner" systemctl --user is-active --quiet docker.service ||
  fail "$owner's Docker user service is not active."
[[ $(as_account "$owner" systemctl --user show -p Type --value docker.service) == notify ]] ||
  fail 'Docker must use Type=notify so its socket exists before the ACL startup hook.'

security_options=$(as_account "$owner" docker --host "$endpoint" info --format '{{json .SecurityOptions}}')
jq -e 'any(.[]; . == "name=rootless")' <<< "$security_options" >/dev/null ||
  fail 'The target Docker daemon is not rootless.'

if existing_endpoint=$(as_account "$admin" docker context inspect "$context" \
  --format '{{.Endpoints.docker.Host}}' 2>/dev/null); then
  [[ $existing_endpoint == "$endpoint" ]] || fail "Context $context already points elsewhere."
fi

run_start docker-access "$owner" "admin=$admin" "select=${3:-no}"

# The owner writes their own configuration and grants access, including on restart.
as_account "$owner" bash -s -- "$admin_uid" "$admin" <<'OWNER_SCRIPT'
set -euo pipefail
umask 077
admin_uid=$1
admin=$2
dropin_directory=$HOME/.config/systemd/user/docker.service.d
mkdir -p "$dropin_directory"
dropin=$dropin_directory/90-infra-admin-$admin.conf

if [[ -L $dropin ]]; then
  echo 'Refusing a symlinked Docker access drop-in.' >&2
  exit 1
fi

pending=$(mktemp "$dropin_directory/.infra-admin.XXXXXX")
trap 'rm -f "$pending"' EXIT

# Ignore ACL hook failures so they cannot take the production daemon down.
cat > "$pending" <<CONF
# Managed by infra-scripts/docker-access.sh for $admin.
[Service]
ExecStartPost=-/usr/bin/setfacl -m u:$admin_uid:--x %t
ExecStartPost=-/usr/bin/setfacl -m u:$admin_uid:rw- %t/docker.sock
CONF

if ! cmp -s "$pending" "$dropin"; then
  if [[ -e $dropin ]]; then
    backup=$(mktemp "$dropin_directory/infra-admin-$admin.backup.XXXXXX")
    cp "$dropin" "$backup"
    echo "Docker access drop-in backup: $backup"
  fi

  mv "$pending" "$dropin"
fi

systemctl --user daemon-reload
setfacl -m "u:$admin_uid:--x" "$XDG_RUNTIME_DIR"
setfacl -m "u:$admin_uid:rw-" "$XDG_RUNTIME_DIR/docker.sock"
OWNER_SCRIPT

if [[ -z ${existing_endpoint:-} ]]; then
  as_account "$admin" docker context create "$context" \
    --description "Rootless Docker owned by $owner" --docker "host=$endpoint"
fi

as_account "$admin" docker --context "$context" ps

if [[ ${3:-} == --use ]]; then
  as_account "$admin" docker context use "$context"
fi

echo "$admin can manage $owner's containers with: docker --context $context ps -a"
echo 'Access is restored on daemon starts. Docker and containers were not restarted.'

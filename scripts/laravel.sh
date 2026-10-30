#!/usr/bin/env bash
# Bootstrap a fresh Laravel site with a per-site, read-only GitHub deploy key.
# Usage: sudo ./laravel.sh DOMAIN USER OWNER/REPO [PHP_VERSION] [direct|tunnel]
# Requires installed nginx, PHP-FPM, MySQL, git, OpenSSH, and runuser. Installs
# no packages. Reuses site.sh/database.sh; database name is USER (max 27 chars).
# Only GitHub OWNER/REPO identifiers are accepted, never arbitrary SSH commands.
#
# Creates the site/user first, generates a dedicated unencrypted Ed25519 key,
# prints only its public key, and requires an interactive "continue" before
# cloning. SSH's normal host-key verification remains enabled. All Git/copy/key
# operations run as the site user, never root. Database credentials stay root-only.
#
# Checkpoints under /var/lib/infra-scripts/laravel/ allow the exact same command
# to resume after the prompt or clone failures. A partially failed site/database
# creation requires manual inspection; it is never silently adopted or retried.
# Existing resources outside this workflow are refused. No files are deleted,
# secrets printed, environment files edited, or repository code executed.
# Composer/npm, migrations, seeders, queue workers, DNS and HTTPS remain manual.

source "$(dirname "$0")/common.sh"

[[ $# -ge 3 && $# -le 5 ]] ||
  fail 'Usage: laravel.sh DOMAIN USER OWNER/REPO [PHP_VERSION] [direct|tunnel]'

host=$1
owner=$2
repository=$3
version=${4:-$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;')}
exposure=${5:-direct}

validate_domain "$host"
validate_name "$owner"
[[ ${#owner} -le 27 ]] || fail 'Use a site username of at most 27 characters for its database.'
[[ $repository =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$ &&
   $repository != */. && $repository != */.. ]] || fail 'Use a GitHub repository such as OWNER/REPO.'
[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'Invalid PHP version.'
[[ $exposure == direct || $exposure == tunnel ]] || fail 'Exposure must be direct or tunnel.'
require_root
[[ -t 0 ]] || fail 'Run interactively: deploy-key setup requires a terminal.'

for command in git ssh ssh-keygen runuser getent "php-fpm$version"; do
  command -v "$command" >/dev/null || fail "Required command not found: $command"
done

scripts_dir=$(cd -- "$(dirname -- "$0")" && pwd)
base=/srv/www/$host

run_start laravel "$host" \
  "owner=$owner" "repository=$repository" "php_version=$version" "exposure=$exposure"

state_parent=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/laravel
state=$state_parent/$host
for directory in "$state_parent" "$state"; do
  [[ ! -L $directory ]] || fail "Refusing symlinked checkpoint directory: $directory"
  mkdir -p -- "$directory"
  [[ -d $directory && -O $directory ]] || fail 'Checkpoint directory must be root-owned.'
  chmod 700 "$directory"
done

# Bind resumable work to all original arguments without evaluating saved text.
configuration=$(printf '%s\n' "$owner" "$repository" "$version" "$exposure")
if [[ -f $state/config ]]; then
  [[ $(cat "$state/config") == "$configuration" ]] ||
    fail 'This site has checkpoints for different arguments. Inspect them before continuing.'
else
  (umask 077; printf '%s\n' "$configuration" > "$state/config")
fi

if [[ ! -f $state/site.done ]]; then
  [[ ! -e $state/site.started ]] ||
    fail "Site creation was interrupted. Inspect $base and $state/site.started before retrying."
  touch "$state/site.started"
  bash "$scripts_dir/site.sh" "$host" "$owner" php "$exposure" "$version"
  touch "$state/site.done"
fi

home_directory=$(getent passwd "$owner" | cut -d: -f6)
[[ -n $home_directory && -d $home_directory ]] || fail 'Site user home directory is missing.'
[[ $home_directory =~ ^/[A-Za-z0-9/_.-]+$ ]] ||
  fail 'Site home path contains characters unsupported by the Git SSH configuration.'

as_site() {
  runuser -u "$owner" -- env -i \
    HOME="$home_directory" USER="$owner" LOGNAME="$owner" \
    PATH=/usr/local/bin:/usr/bin:/bin \
    bash -c 'cd "$HOME"; umask 027; exec "$@"' bash "$@"
}

key=$home_directory/.ssh/infra_deploy_ed25519
checkout=$home_directory/infra-checkout-$host

if [[ ! -f $state/clone.done ]]; then
  as_site mkdir -p "$home_directory/.ssh"
  as_site chmod 700 "$home_directory/.ssh"
  if [[ ! -e $key && ! -e $key.pub ]]; then
    as_site ssh-keygen -q -t ed25519 -N '' -f "$key" -C "$host deploy key"
  fi
  [[ -f $key && ! -L $key && -f $key.pub && ! -L $key.pub ]] ||
    fail "Incomplete or symlinked deploy key. Inspect $key before retrying."
  as_site chmod 600 "$key"

  printf '\nAdd this PUBLIC key at:\nhttps://github.com/%s/settings/keys\n' "$repository"
  echo 'Choose Add deploy key, and leave Allow write access unchecked.'
  as_site cat "$key.pub"
  echo
  read -r -p 'Type continue after adding the deploy key (anything else stops): ' answer ||
    fail 'Input closed. Rerun the same command to resume.'
  [[ $answer == continue ]] || fail 'Stopped. Rerun the same command to resume with the same key.'

  # SSH settings are stored in this checkout only, without editing ~/.ssh/config
  # or disabling host-key checks. Git shell-quotes the fixed key path here.
  ssh_command="ssh -F /dev/null -i '$key' -o IdentitiesOnly=yes -o StrictHostKeyChecking=ask"
  if [[ ! -f $state/checkout.done ]]; then
    [[ ! -e $checkout ]] ||
      fail "Checkout directory already exists: $checkout. Inspect it before retrying."
    as_site git -c core.sshCommand="$ssh_command" clone \
      --config "core.sshCommand=$ssh_command" \
      "git@github.com:$repository.git" "$checkout"
    touch "$state/checkout.done"
  fi

  [[ -f $checkout/artisan && -f $checkout/composer.json ]] ||
    fail 'Repository does not contain artisan and composer.json at its root.'
  # Preserve the site-created temporary/log directories. Never replace them
  # with content from the repository, including symlinks.
  for reserved in tmp logs; do
    [[ ! -e $checkout/$reserved && ! -L $checkout/$reserved ]] ||
      fail "Repository contains reserved site path: $reserved"
  done
  [[ ! -e $base/.env && ! -L $base/.env ]] ||
    fail 'An environment file already exists in the site. Inspect it before copying.'

  as_site cp -a "$checkout/." "$base/"
  touch "$state/clone.done"
fi

if [[ ! -f $state/database.done ]]; then
  [[ ! -e $state/database.started ]] ||
    fail "Database creation was interrupted. Inspect MySQL and $state/database.started before retrying."
  touch "$state/database.started"
  bash "$scripts_dir/database.sh" "$owner"
  touch "$state/database.done"
fi

printf '\nLaravel source ready: %s\n' "$base"
printf 'Database credentials (root-only): /root/database-%s.txt\n' "$owner"
printf 'Switch to the site user: sudo -iu %s\n' "$owner"
printf 'Then: cd %s\n' "$base"
echo 'Next: configure .env, install Composer/npm dependencies, build assets, and run migrations.'
echo 'Do not run seeders without reviewing their production behavior.'
echo 'Configure DNS and HTTPS (or your tunnel) separately before serving the app.'

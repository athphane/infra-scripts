#!/usr/bin/env bash
# Update an existing npm-based Laravel site in place, as its non-root owner.
# Usage: deploy-laravel.sh CHECKOUT BRANCH PHP_VERSION
#   [--migrate] [--queue-restart | --horizon-terminate]
# Requires a clean checkout on BRANCH, a configured .env, Composer, Node/npm,
# flock and /usr/bin/phpVERSION. No sudo, provisioning, maintenance mode, service
# reload, automatic rollback or server-wide run history. Output goes to the caller.
# This script is standalone so a read-only server checkout can be shared by sites.

set -euo pipefail

fail() {
  echo "Error: $*" >&2
  exit 1
}

usage='Usage: deploy-laravel.sh CHECKOUT BRANCH PHP_VERSION [--migrate] [--queue-restart | --horizon-terminate]'
[[ $# -ge 3 ]] || fail "$usage"

project=$1
branch=$2
version=$3
shift 3

migrate=false
worker_restart=''

while (( $# > 0 )); do
  case $1 in
    --migrate)
      migrate=true
      ;;
    --queue-restart | --horizon-terminate)
      [[ -z $worker_restart ]] || fail 'Choose only one worker restart option.'
      worker_restart=$1
      ;;
    *)
      fail "$usage"
      ;;
  esac
  shift
done

[[ $EUID != 0 ]] || fail 'Run as the non-root site owner, without sudo inside the deployment.'
[[ $project == /* ]] || fail 'Use an absolute checkout path.'
[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'PHP version must be major.minor, such as 8.4.'

for command in realpath git flock composer node npm mktemp ln rm; do
  command -v "$command" >/dev/null || fail "Required command not found: $command"
done

git check-ref-format --branch "$branch" >/dev/null || fail 'Use a valid Git branch name.'
php_binary=/usr/bin/php$version
[[ -x $php_binary ]] || fail "Required PHP CLI not found: $php_binary"
composer_binary=$(command -v composer)
project=$(realpath -e -- "$project")
[[ -d $project && -O $project ]] || fail 'The checkout must be owned by the current site user.'

cd -- "$project"
[[ $(git rev-parse --show-toplevel) == "$project" ]] || fail 'Use the root of the application checkout.'

# Keep the lock file: unlinking it would let another process lock a new inode.
git_directory=$(git rev-parse --absolute-git-dir)
exec {deploy_lock_fd}> "$git_directory/infra-deploy.lock"
flock -n "$deploy_lock_fd" || fail 'Another deployment is active for this checkout.'

current_branch=$(git symbolic-ref --quiet --short HEAD) || fail 'Detached HEAD; check out the deployment branch first.'
[[ $current_branch == "$branch" ]] || fail "Checkout is on $current_branch, expected $branch."
[[ -z $(git status --porcelain --untracked-files=normal) ]] ||
  fail 'Checkout has local changes or untracked files. Resolve them before deploying.'
[[ -f .env ]] || fail 'Expected an existing Laravel app with a configured .env.'
if git ls-files --error-unmatch .env >/dev/null 2>&1; then
  fail 'The production .env must be untracked and ignored by Git.'
fi

# Prevent Git/SSH from waiting for a password, host-key prompt or passphrase.
# SSH still reads the site user's normal ~/.ssh/config to select its GitHub key.
export GIT_TERMINAL_PROMPT=0
export GIT_SSH_COMMAND='ssh -o BatchMode=yes -o StrictHostKeyChecking=yes'

printf 'Fetching origin/%s for %s...\n' "$branch" "$project"
git fetch --no-tags origin "refs/heads/$branch"
git merge-base --is-ancestor HEAD FETCH_HEAD ||
  fail 'Local commits are ahead of or diverged from the remote branch. Reconcile them manually.'
if git cat-file -e FETCH_HEAD:.env 2>/dev/null; then
  fail 'The incoming commit tracks .env. Remove it from Git before deploying.'
fi
git merge --ff-only FETCH_HEAD

# Validate the fetched app, so a later fixing commit can recover a failed build.
[[ -f artisan && -f composer.json && -f composer.lock && -f .env ]] ||
  fail 'Expected an existing Laravel app with artisan, composer.json, composer.lock and .env.'
[[ -f package.json && ( -f package-lock.json || -f npm-shrinkwrap.json ) ]] ||
  fail 'This script requires an npm project with a committed npm lockfile.'

node <<'NODE'
const fs = require('node:fs');
const project = JSON.parse(fs.readFileSync('package.json', 'utf8'));

if (project.packageManager && !project.packageManager.startsWith('npm@')) {
  console.error('This script supports npm projects; packageManager selects another manager.');
  process.exit(1);
}

if (!project.scripts || !project.scripts.build) {
  console.error('package.json must define a build script.');
  process.exit(1);
}
NODE

# Composer scripts and npm hooks that invoke bare "php" must use this site's
# version too. The temporary PATH shim never changes the system PHP alternative.
php_directory=$(mktemp -d)
trap 'rm -rf -- "$php_directory"' EXIT
ln -s -- "$php_binary" "$php_directory/php"
export PATH="$php_directory:$PATH"

echo 'Installing Composer dependencies...'
"$php_binary" "$composer_binary" install \
  --no-dev \
  --no-interaction \
  --prefer-dist \
  --optimize-autoloader

echo 'Installing npm dependencies and building assets...'
npm ci --include=dev
npm run build

if [[ $migrate == true ]]; then
  "$php_binary" artisan migrate --force --no-interaction
fi

"$php_binary" artisan optimize --no-interaction

case $worker_restart in
  --queue-restart)
    "$php_binary" artisan queue:restart --no-interaction
    ;;
  --horizon-terminate)
    "$php_binary" artisan horizon:terminate --no-interaction
    ;;
esac

printf 'Deployment complete: %s (%s).\n' "$project" "$(git rev-parse HEAD)"

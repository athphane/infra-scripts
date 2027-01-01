#!/usr/bin/env bash
# Update an existing npm-based Laravel site in place, as its non-root owner.
# Usage: deploy-laravel.sh CHECKOUT BRANCH PHP_VERSION|auto
#   [--migrate] [--queue-restart | --horizon-terminate]
# Requires a clean checkout on BRANCH, a configured .env, Composer, Node/npm,
# flock and /usr/bin/phpVERSION. No sudo, provisioning, maintenance mode, service
# reload, automatic rollback or server-wide run history. Output goes to the caller.
# Optional webhook reporting is configured outside the checkout (docs/push-to-deploy.md).

set -euo pipefail

fail() {
  failure_reason=$*
  echo "Error: $*" >&2
  exit 1
}

usage='Usage: deploy-laravel.sh CHECKOUT BRANCH PHP_VERSION|auto [--migrate] [--queue-restart | --horizon-terminate]'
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

# Share the checkout directory lock with other deploys. A PHP switch needs
# exclusive access and must not open a site-controlled lock file as root.
[[ -d $project && -O $project ]] || fail 'The checkout must be owned by the current site user.'
exec {site_lock}<"$project"
flock -sn "$site_lock" || fail 'A PHP switch is in progress.'

if [[ $version == auto ]]; then
  owner=$(id -un)
  [[ $owner =~ ^[a-z][a-z0-9_]{0,30}$ ]] || fail 'Expected a managed site user.'
  pools=(/etc/php/*/fpm/pool.d/infra-"$owner".conf)
  [[ ${#pools[@]} == 1 && -f ${pools[0]} && ! -L ${pools[0]} ]] ||
    fail 'Cannot detect a unique managed PHP pool.'
  # Imported sites can have root-only pool files. The isolated account
  # identifies the pool even when its settings are private.
  if [[ -r ${pools[0]} ]]; then
    grep -Fxq "php_admin_value[open_basedir] = $(realpath -e -- "$project")/" "${pools[0]}" ||
      fail 'PHP pool does not match the checkout.'
  fi
  version=${pools[0]#/etc/php/}
  version=${version%%/*}
fi

[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || fail 'PHP version must be major.minor, such as 8.4.'

# Reporting is opt-in. Keep timestamps per stage locally and send only two
# requests so an unavailable hub does not delay every deployment step.
report_config=${DEPLOY_REPORT_CONFIG:-${XDG_CONFIG_HOME:-${HOME:-~}/.config}/infra-scripts/deploy-report.json}
report_enabled=false
timeline=()
php_directory=''
failure_reason=''
previous_sha=''
target_sha=''
checkout_locked=false

set_stage() {
  if [[ $report_enabled == true ]]; then
    timeline+=("$1:$EPOCHSECONDS")
  fi
}

send_report() {
  [[ $report_enabled == true ]] || return 0

  timeout -k 1s 6s "$report_helper" _deploy-report "$report_config" "$deployment_id" "$1" "$2" \
    "$project" "$branch" "$version" "$migrate" "$worker_restart" "$failure_reason" \
    "$previous_sha" "$target_sha" "$checkout_locked" "${timeline[@]}" ||
    echo "Warning: deployment report ($1) could not be delivered." >&2
}

finish() {
  local status=$?
  trap - EXIT
  if [[ -n $php_directory ]]; then
    rm -rf -- "$php_directory" || echo 'Warning: temporary PHP directory cleanup failed.' >&2
  fi
  if (( status == 0 )); then
    send_report succeeded "$status"
  else
    send_report failed "$status"
  fi
  exit "$status"
}

if [[ -f $report_config || -n ${DEPLOY_REPORT_CONFIG:-} ]]; then
  report_directory=$(dirname -- "${BASH_SOURCE[0]}")
  report_helper=$report_directory/../tui/infra-tui
  if [[ -x $report_directory/infra ]]; then
    report_helper=$report_directory/infra
  fi
  if report_helper=$(realpath -e -- "$report_helper") && [[ -x $report_helper ]] &&
    report_config=$(realpath -m -- "$report_config") &&
    command -v timeout >/dev/null &&
    read -r deployment_id < /proc/sys/kernel/random/uuid; then
    report_enabled=true
    set_stage preflight
    send_report started ''
  else
    echo 'Warning: deployment reporting requires the compiled infra binary, timeout and Linux UUID support.' >&2
  fi
fi
trap finish EXIT

for command in realpath git flock composer node npm mktemp ln rm; do
  command -v "$command" >/dev/null || fail "Required command not found: $command"
done

git check-ref-format --branch "$branch" >/dev/null || fail 'Use a valid Git branch name.'
php_binary=/usr/bin/php$version
[[ -x $php_binary ]] || fail "Required PHP CLI not found: $php_binary"
composer_binary=$(command -v composer)
resolved_project=$(realpath -e -- "$project") || fail 'Checkout path could not be resolved.'
project=$resolved_project
[[ -d $project && -O $project ]] || fail 'The checkout must be owned by the current site user.'

cd -- "$project"
[[ $(git rev-parse --show-toplevel) == "$project" ]] || fail 'Use the root of the application checkout.'

# Keep the lock file: unlinking it would let another process lock a new inode.
git_directory=$(git rev-parse --absolute-git-dir)
exec {deploy_lock_fd}> "$git_directory/infra-deploy.lock"
set_stage lock
flock -n "$deploy_lock_fd" || fail 'Another deployment is active for this checkout.'

checkout_locked=true
if [[ $report_enabled == true ]]; then
  previous_sha=$(git rev-parse --verify HEAD) || previous_sha=''
fi
set_stage validate_checkout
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

set_stage fetch
printf 'Fetching origin/%s for %s...\n' "$branch" "$project"
git fetch --no-tags origin "refs/heads/$branch"
revision=FETCH_HEAD
if [[ -n ${DEPLOY_COMMIT_SHA:-} ]]; then
  revision=$DEPLOY_COMMIT_SHA
  [[ $revision =~ ^[0-9a-f]{40}$ ]] || fail 'Expected a full Git commit SHA.'
  git merge-base --is-ancestor "$revision" FETCH_HEAD ||
    fail 'Requested deployment commit is outside the fetched branch history.'
fi

if [[ $report_enabled == true ]]; then
  target_sha=$(git rev-parse --verify "$revision") || target_sha=''
fi
set_stage validate_target
git merge-base --is-ancestor HEAD "$revision" ||
  fail 'Local commits are ahead of or diverged from the remote branch. Reconcile them manually.'
if git cat-file -e "${revision}:.env" 2>/dev/null; then
  fail 'The incoming commit tracks .env. Remove it from Git before deploying.'
fi
set_stage update_checkout
git merge --ff-only "$revision"

set_stage validate_app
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
ln -s -- "$php_binary" "$php_directory/php"
export PATH="$php_directory:$PATH"

set_stage composer_install
echo 'Installing Composer dependencies...'
"$php_binary" "$composer_binary" install \
  --no-dev \
  --no-interaction \
  --prefer-dist \
  --optimize-autoloader

echo 'Installing npm dependencies and building assets...'
set_stage npm_install
npm ci --include=dev
set_stage asset_build
npm run build

if [[ $migrate == true ]]; then
  set_stage migrate
  "$php_binary" artisan migrate --force --no-interaction
fi

set_stage optimize
"$php_binary" artisan optimize --no-interaction

case $worker_restart in
  --queue-restart)
    set_stage queue_restart
    "$php_binary" artisan queue:restart --no-interaction
    ;;
  --horizon-terminate)
    set_stage horizon_terminate
    "$php_binary" artisan horizon:terminate --no-interaction
    ;;
esac

# Supervisor restarts the site-owned agent on TERM. Never give the deploy
# account access to Supervisor's root control socket or start a stopped agent.
agent=infra-nightwatch-$(id -un)
agent_config=/etc/supervisor/conf.d/$agent.conf
if [[ -r $agent_config ]] &&
   grep -Fxq "# Managed by infra-scripts laravel-nightwatch: ${agent#infra-nightwatch-}" "$agent_config" &&
   grep -Fxq "directory=$project" "$agent_config"; then
  set_stage nightwatch_restart
  command_line=$(sed -n 's/^command=//p' "$agent_config")
  [[ $command_line == "$php_binary $project/artisan nightwatch:agent --listen-on=127.0.0.1:"* ]] ||
    fail 'Unexpected Nightwatch agent command. Check the configured PHP version.'
  for process in /proc/[0-9]*; do
    [[ -O $process && -r $process/cmdline ]] || continue
    mapfile -d '' -t args 2>/dev/null < "$process/cmdline" || continue
    [[ ${#args[@]} == 4 && ${args[*]} == "$command_line" ]] || continue
    grep -zFxq "SUPERVISOR_PROCESS_NAME=$agent" "$process/environ" || continue
    kill -TERM "${process##*/}"
    echo 'Requested Nightwatch agent restart.'
    break
  done
fi

printf 'Deployment complete: %s (%s).\n' "$project" "$(git rev-parse HEAD)"


set -euo pipefail
fail() {
    echo "$1" >&2
    exit 1
}

script=$(realpath -e /usr/local/bin/infra)
[[ "$script" == */scripts/infra.sh && -x "$script" ]] || fail "Unexpected dashboard shortcut"
cd "$(dirname "$script")/.."
[[ -O . && -O .git ]] || fail "Log in as the checkout owner"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || fail "Unexpected repository root"
git ls-files --error-unmatch scripts/infra.sh >/dev/null
[[ "$(git symbolic-ref -q HEAD)" == refs/heads/main ]] || fail "Expected branch main"
changes=$(git status --porcelain --untracked-files=all)
[[ -z "$changes" ]] || fail "Uncommitted files in checkout"

export GIT_TERMINAL_PROMPT=0
current=$(git rev-parse HEAD)
if [[ $# == 0 ]]; then
    target=$(git ls-remote --exit-code origin refs/heads/main)
    printf '%s %s\n' "$current" "${target%%[[:space:]]*}"
    exit 0
fi

[[ "$current" == "$1" ]] || fail "Installed revision changed since preview"
git fetch --no-tags origin refs/heads/main
[[ "$(git rev-parse FETCH_HEAD)" == "$2" ]] || fail "Origin changed since preview"
git merge-base --is-ancestor "$1" "$2" || fail "Update is not a fast-forward"
# Build the proposed revision first. A failed build leaves the running version intact.
pending=
if git cat-file -e "$2:tui/go.mod" 2>/dev/null; then
    command -v go >/dev/null || fail "Install Go before upgrading this dashboard"
    pending=$(mktemp -d .git/infra-build.XXXXXXXX)
    trap 'rm -rf -- "$pending"' EXIT
    git archive "$2" tui | tar -x -C "$pending"
    (cd "$pending/tui" && GOTOOLCHAIN=auto go build -buildvcs=false -mod=readonly -o infra-tui .)
fi
git merge --ff-only --no-overwrite-ignore "$2" >/dev/null
[[ "$(git rev-parse HEAD)" == "$2" ]] || fail "Installed revision verification failed"
if [[ -n ${pending:-} ]]; then
    mv -fT -- "$pending/tui/infra-tui" tui/infra-tui
fi
printf '%s\n' "$2"

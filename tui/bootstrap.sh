
set -eu
dir="$HOME/$1"
revision=$2
origin=$3
mode=$4
shift 4
[[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || exit 1
trap 'rm -rf -- "$dir"' EXIT
source /etc/os-release
[[ "$ID" == ubuntu && -d /run/systemd/system ]] || {
    echo "Expected Ubuntu with systemd" >&2
    exit 1
}

privileged=()
if (( EUID != 0 )); then
    privileged=(sudo)
fi
if ! command -v git >/dev/null; then
    "${privileged[@]}" apt-get update
    "${privileged[@]}" apt-get install -y git
fi

checkout="$dir/repo"
if [[ "$mode" == dashboard ]]; then
    checkout="$HOME/infra-scripts"
    [[ "$(id -un)" == "$1" && "$EUID" != 0 ]] || exit 1
fi


# Never merge into or replace an existing administrator checkout.
mkdir -m 700 -- "$checkout"
git init -q -b main "$checkout"
cd "$checkout"
git fetch -q "$dir/main.bundle" refs/remotes/origin/main
[[ "$(git rev-parse FETCH_HEAD)" == "$revision" ]] || exit 1
git checkout -q -B main FETCH_HEAD
git remote add origin "$origin"
git update-ref refs/remotes/origin/main "$revision"
git branch -q --set-upstream-to=origin/main main

if [[ "$mode" == dashboard ]]; then
    sudo ./scripts/install-infra.sh
    /usr/local/bin/infra --help >/dev/null
else
    "${privileged[@]}" ./scripts/provision.sh "$@"
fi

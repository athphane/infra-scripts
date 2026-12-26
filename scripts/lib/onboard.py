"""Provision one new host using a published Git revision and interactive SSH."""

from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

from infra_ui import choose
from inventory.monitor import valid_host


ROOT = Path(__file__).resolve().parents[2]
REF = "refs/remotes/origin/main"
UPLOAD = r"""
set -eu
umask 077
dir=$(mktemp -d "$HOME/.infra-bootstrap.XXXXXXXXXX")
trap 'rm -f -- "$dir/main.bundle"; rmdir -- "$dir"' ERR
cat > "$dir/main.bundle"
printf '%s\n' "${dir##*/}"
"""

CHECKOUT = r"""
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
"""

INSTALL = r"""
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

""" + CHECKOUT + r"""
if [[ "$mode" == dashboard ]]; then
    sudo ./scripts/install-infra.sh
    /usr/local/bin/infra --help >/dev/null
else
    "${privileged[@]}" ./scripts/provision.sh "$@"
fi
"""


def register(commands):
    parser = commands.add_parser("provision", help="Onboard one fresh Ubuntu server over SSH")
    parser.add_argument("name", help="New registry name")
    parser.add_argument("host", help="Initial SSH destination, for example root@web-a")
    parser.add_argument("github_user", help="Account publishing the administrator's SSH keys")
    parser.add_argument("login", help="Non-root administrator username")
    parser.add_argument("--group", default="default")
    parser.add_argument("--web", action="store_true")
    parser.add_argument("--security-updates", action="store_true")
    parser.add_argument("--dry-run", action="store_true", help="Show plan without connecting")
    parser.add_argument("--finish", action="store_true", help="Only install and register after provisioning")


def git(*args):
    try:
        return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()
    except subprocess.CalledProcessError as error:
        raise ValueError("Cannot prepare published main. Check origin and fetch main.") from error


def source():
    origin = git("remote", "get-url", "origin")
    prefix = r"(?:git@[\w.-]+:|https://[\w.-]+(?::\d+)?/|ssh://git@[\w.-]+(?::\d+)?/)"
    if not re.fullmatch(prefix + r"[\w./-]+", origin):
        raise ValueError("Use a credential-free HTTPS or Git SSH origin.")
    return origin, git("rev-parse", "--verify", REF)


def stage(host, bundle, revision, origin, mode, arguments):
    ssh = ["ssh", "-oStrictHostKeyChecking=yes", "-oControlPath=none", "-oForwardAgent=no"]
    if mode == "dashboard":
        ssh.extend(["-oPreferredAuthentications=publickey", "-oPasswordAuthentication=no"])

    # A separate binary channel keeps the interactive terminal free for sudo and passwd.
    with bundle.open("rb") as stream:
        upload = subprocess.run(
            [*ssh, "-T", "--", host, shlex.join(["bash", "-c", UPLOAD])],
            stdin=stream, stdout=subprocess.PIPE, text=True,
        )
    directory = upload.stdout.strip()
    if upload.returncode or not re.fullmatch(r"\.infra-bootstrap\.[a-zA-Z0-9]{10}", directory):
        raise ValueError(f"Git bundle upload failed for {host}. Check the account's home directory.")

    command = shlex.join(["bash", "-c", INSTALL, "infra", directory, revision, origin, mode, *arguments])
    result = subprocess.run([*ssh, "-t", "--", host, command])
    if result.returncode:
        raise ValueError(f"{mode} failed on {host}. Inspect the server before retrying.")


def run(args):
    if not valid_host(args.host) or not re.fullmatch("[A-Za-z0-9][A-Za-z0-9-]{0,38}", args.github_user):
        raise ValueError("Invalid SSH destination or GitHub username.")
    if not re.fullmatch("[a-z][a-z0-9_]{0,30}", args.login) or args.login == "root":
        raise ValueError("Expected a non-root administrator username.")
    if args.finish and (args.web or args.security_updates):
        raise ValueError("--finish skips provisioning. Omit provisioning flags.")

    admin = args.login + "@" + args.host.split("@")[-1]
    origin, revision = source()
    arguments = [args.github_user, args.login]
    if args.web:
        arguments.append("--web")
    if args.security_updates:
        arguments.append("--security-updates")

    print(f"Register {args.name} ({args.group}) as {admin}")
    print(f"Transfer main and its Git history from {origin} at {revision}")
    if not args.finish:
        print(f"Initial session: {args.host} · provision.sh {shlex.join(arguments)}")
        print("Changes SSH, firewall, swap and accounts. Keep the provider console available.")
        print(f"At the verification pause, open a second terminal and run:\n"
              f"ssh -oControlPath=none -oPreferredAuthentications=publickey {admin}\n"
              "sudo -k\nsudo -v")
        print("Keep the verified administrator session open through dashboard installation.")
    print(f"Install Gum and /usr/local/bin/infra from {admin}:~/infra-scripts", flush=True)
    if args.dry_run:
        return None
    if not (sys.stdin.isatty() and sys.stdout.isatty() and shutil.which("gum")):
        raise ValueError("Provisioning requires a terminal and Gum.")
    if choose(f"Continue with {args.name} ({admin})?", ["Cancel", "Continue"]) != "Continue":
        sys.exit(130)

    with tempfile.TemporaryDirectory() as directory:
        bundle = Path(directory) / "main.bundle"
        git("bundle", "create", str(bundle), REF)
        bundled = git("bundle", "list-heads", str(bundle)).split()
        published = git("ls-remote", "--exit-code", "origin", "refs/heads/main").split()
        if bundled != [revision, REF] or published != [revision, "refs/heads/main"]:
            raise ValueError("Origin changed. Fetch main and review the new revision.")
        if not args.finish:
            stage(args.host, bundle, revision, origin, "provision", arguments)
        stage(admin, bundle, revision, origin, "dashboard", [args.login])
    return admin

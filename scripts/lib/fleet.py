"""Inspect and fast-forward the installed dashboard through the checkout owner's SSH login."""

from concurrent.futures import ThreadPoolExecutor
import re
import shlex
import shutil
import sys

from infra_ui import choose, clean
from inventory import monitor


# Run independently of the installed CLI version so older dashboards can upgrade.
# Only the two validated commit IDs vary between preview and application.
CHECKOUT = r"""
set -eu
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
git merge --ff-only --no-overwrite-ignore "$2" >/dev/null
[[ "$(git rev-parse HEAD)" == "$2" ]] || fail "Installed revision verification failed"
printf '%s\n' "$2"
"""


def checkout(host, *revisions):
    command = shlex.join(["bash", "-c", CHECKOUT, "infra", *revisions])
    return monitor.ssh(host, command, timeout=120 if revisions else 30)


def inspect(entry):
    output, ok = checkout(entry["ssh"])
    if not ok:
        return None, output
    fields = output.split()
    revision = r"[0-9a-f]{40}(?:[0-9a-f]{24})?"
    if len(fields) != 2 or not all(re.fullmatch(revision, field) for field in fields):
        return None, "Invalid version response"
    current, target = fields
    if current == target:
        return (), f"{current[:12]}   current"
    return (current, target), f"{current[:12]} → {target[:12]}   origin/main"


def drift(entry):
    output, ok = monitor.remote(entry["ssh"])
    if not ok:
        return None, output
    _, marker, changes = output.rpartition("\nCONFIGURATION\n")
    if not marker or not changes:
        return None, "Missing configuration report"
    if changes.startswith(("Comparison unavailable.", "No baseline saved.")):
        return None, changes
    return (), changes


def preview(servers, *, configuration=False):
    check = drift if configuration else inspect
    with ThreadPoolExecutor(max_workers=5) as pool:
        results = list(pool.map(check, servers.values()))

    lines = []
    pending = {}
    complete = bool(servers)
    for (name, entry), (revisions, message) in zip(servers.items(), results):
        host = entry["ssh"]
        lines.append(f"── {name} ({host}) ──\n{message}")
        if revisions is None:
            complete = False
        elif revisions:
            pending[host] = revisions
    return clean("\n\n".join(lines) or "No registered servers."), pending, complete


def run(servers, command, dry_run=False):
    report, pending, complete = preview(servers, configuration=command == "drift")
    print(report, flush=True)
    if not complete:
        if command == "update":
            print("Incomplete preview. No updates started.")
        return 1
    if command != "update" or dry_run or not pending:
        return 0

    if not (sys.stdin.isatty() and sys.stdout.isatty() and shutil.which("gum")):
        raise ValueError("Updating requires a terminal and Gum. Use --dry-run for a preview.")
    prompt = f"Fast-forward {len(pending)} dashboard checkout(s) to the revisions above?"
    if choose(prompt, ["Cancel", "Update dashboards"]) != "Update dashboards":
        return 130

    for host, (current, target) in pending.items():
        print(f"Updating {host} …", flush=True)
        output, ok = checkout(host, current, target)
        if not ok or output != target:
            print(clean(f"Stopped on {host}. Verify its checkout before retrying. {output}"))
            return 1
        print(f"Verified {host} at {target[:12]}")
    return 0

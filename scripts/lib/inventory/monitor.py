"""Server-wide backup ages, configuration comparisons and remote reports."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


STATE = Path(os.environ.get("INFRA_STATE_DIR", "/var/lib/infra-scripts"))
BASELINE = "monitor-baseline.json"


def backups(state=STATE, now=None):
    now = now or datetime.now(timezone.utc)
    rows = []
    names = {path.stem for path in state.glob("mysql-backup-*.last")}
    names.update(path.stem for path in (state / "runs").glob("mysql-backup-*.json"))
    for name in sorted(names):
        database = name.removeprefix("mysql-backup-")
        marker = state / (name + ".last")
        record = state / "runs" / (name + ".json")
        try:
            run = json.loads(record.read_text()) if record.is_file() else {}
            if not isinstance(run, dict):
                raise ValueError
            options = run.get("options", [])
            if not isinstance(options, list):
                raise ValueError
            backup = "action=backup" in options
            failed = backup and run.get("result") == "failed"
            if marker.is_file():
                stamp = marker.read_text().strip()
            elif backup and run.get("result") == "succeeded":
                # A pre-monitoring run can prove success only for that specific action.
                stamp = run["finished_at"]
            else:
                stamp = None

            status = "last backup unknown"
            if stamp:
                when = datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
                hours = (now - when).total_seconds() / 3600
                if hours >= 0:
                    status = f"{stamp} ({hours:.1f}h ago)"
                    if hours >= 24:
                        status += " · over 24h"
            if failed:
                status += " · latest backup failed"
        except (OSError, ValueError, KeyError, TypeError):
            status = "backup record unreadable"
        rows.append(f"{database}   {status}")
    return rows or ["No MySQL backup records."]


def snapshot(root=Path("/")):
    hashes = {}
    patterns = [
        "etc/nginx/sites-enabled/*",
        "etc/php/*/fpm/pool.d/infra-*.conf",
        "etc/supervisor/conf.d/infra-laravel-*.conf",
        "var/spool/cron/crontabs/*",
    ]
    for pattern in patterns:
        for path in root.glob(pattern):
            if path.name.startswith("."):
                continue
            # Only follow the standard nginx link into sites-available.
            source = path
            if path.is_symlink():
                target = root / "etc/nginx/sites-available" / path.name
                destination = os.readlink(path)
                resolved = Path(os.path.abspath(path.parent / destination))
                if path.parent != root / "etc/nginx/sites-enabled" or resolved != target or target.is_symlink():
                    link = os.fsencode(destination)
                    hashes[str(path.relative_to(root))] = "link:" + hashlib.sha256(link).hexdigest()
                    continue
                source = target
            if not source.is_file():
                raise ValueError(f"Cannot inspect {path}")
            content = source.read_bytes()
            if path.parent.name == "crontabs" and b"infra-scripts laravel-scheduler" not in content:
                continue
            hashes[str(path.relative_to(root))] = hashlib.sha256(content).hexdigest()
    return hashes


def compare(current, state=STATE):
    path = state / BASELINE
    if not path.exists():
        return ["No baseline saved."]
    previous = json.loads(path.read_text())
    if not isinstance(previous, dict):
        raise ValueError("Invalid baseline")

    changes = []
    for name in sorted(previous.keys() | current.keys()):
        if name not in current:
            changes.append(f"Removed  {name}")
        elif name not in previous:
            changes.append(f"Added    {name}")
        elif previous[name] != current[name]:
            changes.append(f"Changed  {name}")
    return changes or ["No configuration changes."]


def save(current, state=STATE):
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = state.lstat()
    if state.is_symlink() or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError("Unsafe monitoring state directory.")
    with tempfile.NamedTemporaryFile(mode="w", dir=state, delete=False) as pending:
        try:
            json.dump(current, pending, sort_keys=True)
            pending.flush()
            os.replace(pending.name, state / BASELINE)
        finally:
            Path(pending.name).unlink(missing_ok=True)


def report():
    try:
        drift = compare(snapshot())
    except (ValueError, OSError) as error:
        drift = [f"Comparison unavailable. {error}"]
    return "\n".join(["MYSQL BACKUPS", *backups(), "", "CONFIGURATION", *drift])


def valid_host(host):
    return re.fullmatch(r"(?:[a-zA-Z0-9_][\w.-]*@)?[a-zA-Z0-9_][\w.-]*", host) is not None


def remote(host, *, inventory=False):
    report = "inventory --json" if inventory else "monitor"
    return ssh(host, "sudo -n /usr/local/bin/infra " + report)


def ssh(host, remote_command, *, timeout=30):
    if not valid_host(host):
        return "Invalid SSH destination.", False
    try:
        command = [
            "ssh", "-nT", "-oBatchMode=yes", "-oConnectTimeout=5",
            "-oStrictHostKeyChecking=yes", "--", host,
            remote_command,
        ]
        result = subprocess.run(
            command,
            capture_output=True, text=True, errors="replace", timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return f"SSH unavailable. Timed out after {timeout} seconds.", False
    except OSError as error:
        return f"SSH unavailable. {error}", False
    if result.returncode:
        return f"Remote check failed ({result.returncode}). {result.stderr.strip()}", False
    return result.stdout.strip(), True


def fleet(hosts):
    with ThreadPoolExecutor(max_workers=5) as pool:
        results = list(pool.map(remote, hosts))
    blocks = [f"── {host} ──\n{output}" for host, (output, ok) in zip(hosts, results)]
    return "\n\n".join(blocks), all(ok for output, ok in results)

"""Inspect Laravel scheduler configuration without running scheduled jobs."""

from datetime import datetime, timezone
import json
import pwd
import re
import subprocess
from pathlib import Path


BEGIN = '# BEGIN infra-scripts laravel-scheduler'
END = '# END infra-scripts laravel-scheduler'


def _cron_command(*args):
    return subprocess.run(
        args,
        capture_output=True,
        text=True,
        errors='replace',
        env={'LC_ALL': 'C', 'PATH': '/usr/sbin:/usr/bin:/sbin:/bin'},
        timeout=5,
    )


def _daemon_state(root):
    if root != Path('/'):
        return 'unknown'

    try:
        result = _cron_command('systemctl', 'is-active', 'cron')
    except (OSError, subprocess.TimeoutExpired):
        return 'unknown'

    state = result.stdout.strip()
    return state if state in ('active', 'inactive', 'failed') else 'unknown'


def _crontab(owner, root):
    if root != Path('/'):
        try:
            return (root / 'var/spool/cron/crontabs' / owner).read_text(errors='replace')
        except FileNotFoundError:
            return ''

    result = _cron_command('crontab', '-u', owner, '-l')
    if result.returncode == 0:
        return result.stdout
    if result.returncode == 1 and result.stderr.strip() == f'no crontab for {owner}':
        return ''
    return None


def _scheduler(site, root, daemon):
    owner = site.get('user')
    if not re.fullmatch('[a-z][a-z0-9_]{0,30}', owner or '') or owner == 'root':
        return 'Unknown'

    try:
        table = _crontab(owner, root)
    except (OSError, subprocess.TimeoutExpired):
        return 'Unknown'
    if table is None:
        return 'Unknown'

    lines = table.splitlines()
    entries = [
        line for line in lines
        if not line.lstrip().startswith('#') and re.search(r'schedule:(run|work)\b', line)
    ]
    if BEGIN not in lines and END not in lines:
        return 'Unmanaged' if entries else 'No user entry'

    # Require the exact block produced by laravel-scheduler.sh for this app.
    expected = (
        f"* * * * * cd '{site['path']}' && /usr/bin/php{site['php']} "
        "artisan schedule:run >> /dev/null 2>&1"
    )
    tracked = expected + (
        f'; result=$?; /usr/bin/logger -t infra-scheduler -- "{site["path"]} exit=$result"; exit "$result"'
    )
    if lines.count(BEGIN) != 1 or lines.count(END) != 1 or entries not in ([expected], [tracked]):
        return 'Check crontab'
    start = lines.index(BEGIN)
    if lines[start:start + 3] != [BEGIN, entries[0], END]:
        return 'Check crontab'

    site['history_enabled'] = entries[0] == tracked
    return f'Configured · cron {daemon}'


def attach(sites, root: Path) -> None:
    daemon = None
    for site in sites:
        site['history_enabled'] = False
        if not site['laravel']:
            site['scheduler'] = '—'
            continue

        if daemon is None:
            daemon = _daemon_state(root)
        site['scheduler'] = _scheduler(site, root, daemon)


def tasks(site):
    return artisan(site, "schedule:list")


def artisan(site, command) -> list[str]:
    """Boot application code only on demand, with the site's unprivileged identity."""
    if not site['laravel']:
        return ['No Laravel application detected.']

    owner = site.get('user')
    version = site.get('php')
    if not re.fullmatch('[a-z][a-z0-9_]{0,30}', owner or ''):
        return ['Unknown site user.']
    if not re.fullmatch(r'[0-9]+\.[0-9]+', version or ''):
        return ['Unknown PHP version.']

    try:
        account = pwd.getpwnam(owner)
    except (KeyError, OSError):
        return ['Site user unavailable.']
    if account.pw_uid == 0:
        return ['Refusing to run Artisan as root.']

    try:
        result = subprocess.run(
            [f'/usr/bin/php{version}', 'artisan', command, '--no-ansi', '--no-interaction'],
            cwd=site['path'],
            user=account.pw_uid,
            group=account.pw_gid,
            extra_groups=[],
            env={
                'USER': owner,
                'LOGNAME': owner,
                'HOME': account.pw_dir,
                'PATH': '/usr/local/bin:/usr/bin:/bin',
            },
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors='replace',
            timeout=15,
        )
    except subprocess.TimeoutExpired:
        return [f'Artisan {command} timed out.']
    except OSError:
        return ['Cannot start Artisan. Check the PHP CLI and application directory.']

    if result.returncode:
        return [f'Artisan {command} failed. Check the application logs.']

    # Application output can contain terminal control characters even with --no-ansi.
    lines = [
        ''.join(c for c in line.expandtabs() if c.isprintable())
        for line in result.stdout.splitlines() if line.strip()
    ]
    return lines or ['Artisan returned no information.']


def history(site):
    if not site.get("history_enabled"):
        return ["Tracking off. Configure the managed scheduler to record future runs."]

    try:
        uid = pwd.getpwnam(site["user"]).pw_uid
        result = _cron_command(
            "journalctl", "--no-pager", "--quiet", "--reverse", "--output=json",
            "--lines=30", "--identifier=infra-scheduler", f"_UID={uid}",
        )
    except (KeyError, OSError, subprocess.TimeoutExpired):
        return ["Scheduler journal unavailable."]
    if result.returncode:
        return ["Scheduler journal unavailable."]

    rows = []
    pattern = re.escape(site["path"]) + r" exit=([0-9]{1,3})"
    for line in result.stdout.splitlines():
        try:
            event = json.loads(line)
            match = re.fullmatch(pattern, event["MESSAGE"])
            if not match:
                continue
            seconds = int(event["__REALTIME_TIMESTAMP"]) / 1_000_000
            when = datetime.fromtimestamp(seconds, timezone.utc)
        except (KeyError, TypeError, ValueError, OverflowError, OSError):
            continue
        code = int(match[1])
        status = "completed" if not code else f"failed (exit {code})"
        rows.append(f"{when:%Y-%m-%d %H:%M:%S} UTC   {status}")

    return rows or ["No recorded scheduler exits in the journal."]

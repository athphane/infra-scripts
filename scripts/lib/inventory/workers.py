"""Join laravel-worker.sh groups to their sites and one Supervisor snapshot."""

import configparser
from pathlib import Path
import re
import subprocess


GROUP = re.compile(r'infra-laravel-([a-z][a-z0-9_]{0,30})-([a-z][a-z0-9_]{0,30})')
PROCESS = re.compile(
    r'(?P<program>infra-laravel-[a-z0-9_-]+):(?P<process>(?P=program)_\d+)\s+'
    r'(?P<state>RUNNING|STARTING|STOPPING|STOPPED|EXITED|BACKOFF|FATAL|UNKNOWN)\b'
    r'(?:\s+(?P<details>pid \d+, uptime (?:\d+ days?, )?\d+:\d+:\d+))?'
)


def status(root):
    config = root / 'etc/supervisor/supervisord.conf'
    try:
        result = subprocess.run(
            ['supervisorctl', '-c', str(config), 'status'],
            capture_output=True,
            text=True,
            errors='replace',
            timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None

    # Supervisor returns 3 when a child is down, even in an unrelated group.
    if result.returncode not in (0, 3):
        return None

    groups = {}
    for line in result.stdout.splitlines():
        match = PROCESS.match(line)
        if not match:
            continue

        state = match['state']
        description = f"{match['process']}  {state}"
        if match['details']:
            description += f"  {match['details']}"

        groups.setdefault(match['program'], []).append((state, description))
    return groups


def read_group(file, owner, name, app):
    if file.is_symlink() or not file.is_file():
        raise ValueError('Expected a regular configuration file')

    # Supervisor uses its own interpolation syntax for process names and logs.
    config = configparser.ConfigParser(interpolation=None)
    with file.open(encoding='utf-8') as stream:
        if stream.readline().strip() != f'# Managed by infra-scripts laravel-worker: {owner}/{name}':
            return None
        config.read_file(stream)

    section = config[f'program:{file.stem}']
    if section['user'] != owner or Path(section['directory']) != Path(app):
        return None

    command = section['command'].split()
    if len(command) < 4 or command[2] != 'queue:work' or Path(command[1]) != Path(app) / 'artisan':
        raise ValueError('Unexpected worker command')

    expected = int(section['numprocs'])
    if expected < 1 or not re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_-]*', command[3]):
        raise ValueError('Invalid worker settings')

    queue = 'connection default'
    for argument in command[4:]:
        if argument.startswith('--queue='):
            queue = argument.split('=', 1)[1]
            if not re.fullmatch(r'[A-Za-z0-9_.,{}:-]+', queue):
                raise ValueError('Invalid queue list')

    return {
        'program': file.stem,
        'name': name,
        'connection': command[3],
        'queue': queue,
        'expected': expected,
        'running': None,
        'processes': [],
    }


def attach(sites, root: Path):
    directory = root / 'etc/supervisor/conf.d'
    for site in sites:
        site['workers'] = []
        site['workers_error'] = ''

    try:
        files = sorted(directory.iterdir())
    except FileNotFoundError:
        return
    except OSError:
        for site in sites:
            if site['type'] == 'php':
                site['workers_error'] = 'Cannot read Supervisor configuration directory'
        return

    by_owner = {site['user']: site for site in sites if site['type'] == 'php'}
    for file in files:
        match = GROUP.fullmatch(file.stem)
        if file.suffix != '.conf' or not match:
            continue

        owner, name = match.groups()
        site = by_owner.get(owner)
        if not site or not site['path']:
            continue

        try:
            group = read_group(file, owner, name, site['path'])
        except (OSError, ValueError, KeyError, configparser.Error):
            site['workers_error'] = 'Cannot read one or more managed worker configurations'
            continue

        if group:
            site['workers'].append(group)

    if not any(site['workers'] for site in sites):
        return

    snapshot = status(root)
    for site in sites:
        for group in site['workers']:
            if snapshot is None:
                site['workers_error'] = 'Supervisor status unavailable'
                break

            rows = snapshot.get(group['program'], [])
            group['running'] = sum(state == 'RUNNING' for state, _ in rows)
            group['processes'] = [description for _, description in rows]

#!/usr/bin/env bash
# Exercise crontab preservation and failure handling without changing host jobs.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])

with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    scripts = work / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)
    mocks = work / 'bin'
    mocks.mkdir()
    project = work / 'app'
    (project / 'vendor').mkdir(parents=True)
    for name in ('artisan', 'composer.json', 'vendor/autoload.php'):
        (project / name).touch()

    # Only the copied fixture bypasses root checks and selects fixture PHP.
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')
    entry = scripts / 'laravel-scheduler.sh'
    entry.write_text(entry.read_text().replace(
        'php_binary=/usr/bin/php$version',
        'php_binary=$FIXTURE_BIN/php$version',
    ))

    def executable(name, body):
        path = mocks / name
        path.write_text('#!/bin/bash\nset -euo pipefail\n' + body + '\n')
        path.chmod(0o755)

    executable('id', '''
case ${@: -1} in
    site) echo 1001 ;;
    root) echo 0 ;;
    *) exit 1 ;;
esac
''')
    executable('runuser', '''
[[ $1 == -u && $2 == site && $3 == -- ]]
shift 3
exec "$@"
''')
    executable('systemctl', '''
[[ $* == 'is-active --quiet cron' ]]
[[ ! -e $FIXTURE_WORK/cron-stopped ]]
''')
    for version in ('8.4', '8.5'):
        executable(f'php{version}', 'exit 99')

    executable('crontab', '''
[[ $1 == -u && $2 == site && $# == 3 ]]
if [[ $3 == -l ]]; then
    if [[ -e $FIXTURE_WORK/read-error ]]; then
        echo 'partial output'
        echo 'cannot read crontab: permission denied' >&2
        exit 1
    fi
    if [[ ! -e $FIXTURE_WORK/crontab ]]; then
        echo 'no crontab for site' >&2
        exit 1
    fi
    cat "$FIXTURE_WORK/crontab"
else
    [[ ! -e $FIXTURE_WORK/install-error ]] || exit 23
    cp -- "$3" "$FIXTURE_WORK/crontab"
    echo installed >> "$FIXTURE_WORK/writes"
fi
''')

    state = work / 'state'
    table = work / 'crontab'
    writes = work / 'writes'
    environment = dict(
        os.environ,
        PATH=f'{mocks}:' + os.environ['PATH'],
        FIXTURE_BIN=str(mocks),
        FIXTURE_WORK=str(work),
        INFRA_STATE_DIR=str(state),
    )

    def run(*args, expected=0):
        arguments = args or ('site', str(project), '8.4')
        result = subprocess.run(
            ['bash', str(entry), *arguments],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode == expected, result
        return result

    def backup_files():
        return set((state / 'backups').glob('crontab-*'))

    # Invalid arguments and missing prerequisites never install anything.
    for arguments in (
        ('site',),
        ('bad-user', str(project), '8.4'),
        ('root', str(project), '8.4'),
        ('missing', str(project), '8.4'),
        ('site', 'relative/path', '8.4'),
        ('site', str(project) + '/bad%path', '8.4'),
        ('site', str(project) + '/bad\npath', '8.4'),
        ('site', str(project), '8.4;echo'),
        ('site', str(project), '9.9'),
        ('site', str(work), '8.4'),
    ):
        run(*arguments, expected=1)
    (project / 'vendor/autoload.php').unlink()
    run(expected=1)
    (project / 'vendor/autoload.php').touch()
    (work / 'cron-stopped').touch()
    run(expected=1)
    (work / 'cron-stopped').unlink()
    assert not table.exists() and not writes.exists()

    # An absent crontab gets a scheduler, without executing PHP or Artisan.
    run()
    installed = table.read_text()
    assert f"* * * * * cd '{project}' && {mocks}/php8.4 artisan schedule:run" in installed
    assert installed.endswith('# END infra-scripts laravel-scheduler\n')
    executable('logger', 'echo "$*" > "$FIXTURE_WORK/event"')
    command = installed.splitlines()[1].split(' ', 5)[5]
    command = command.replace('/usr/bin/logger', str(mocks / 'logger'))
    result = subprocess.run(['/bin/sh', '-c', command], env=environment)
    assert result.returncode == 99
    assert (work / 'event').read_text().strip() == f'-t infra-scheduler -- {project} exit=99'

    sys.path.insert(0, str(scripts / 'lib'))
    from inventory import schedules
    site = dict(user='site', path=str(project), php='8.4', laravel=True)
    spool = work / 'var/spool/cron/crontabs'
    spool.mkdir(parents=True)
    (spool / 'site').write_text(installed.replace(str(mocks), '/usr/bin'))
    schedules.attach([site], work)
    assert site['history_enabled']
    assert len(backup_files()) == 1
    empty_backup = next(iter(backup_files()))
    assert empty_backup.read_bytes() == b''
    assert empty_backup.stat().st_mode & 0o777 == 0o600

    # Identical reruns don't write again or create another backup.
    backups_before = backup_files()
    writes_before = writes.read_bytes()
    assert 'already configured' in run().stdout
    assert table.read_text() == installed
    assert writes.read_bytes() == writes_before
    assert backup_files() == backups_before

    # Unrelated jobs, environment settings and comments survive a PHP update.
    original = (
        'SHELL=/bin/sh\nMAILTO=ops@example.com\n'
        '# old example: php artisan schedule:run\n'
        '15 2 * * * /usr/local/bin/backup\n'
    )
    table.write_text(original + installed)
    before_update = table.read_bytes()
    run('site', str(project), '8.5')
    updated = table.read_text()
    assert updated.startswith(original)
    assert 'php8.5 artisan schedule:run' in updated
    assert 'php8.4 artisan schedule:run' not in updated
    assert updated.count('# BEGIN infra-scripts laravel-scheduler') == 1
    new_backup = (backup_files() - backups_before).pop()
    assert new_backup.read_bytes() == before_update

    # Failed reads cannot clobber existing jobs, even with partial stdout.
    (work / 'read-error').touch()
    before = table.read_bytes()
    writes_before = writes.read_bytes()
    backups_before = backup_files()
    result = run(expected=1)
    assert 'Unable to read' in result.stderr
    assert table.read_bytes() == before
    assert writes.read_bytes() == writes_before
    assert backup_files() == backups_before
    (work / 'read-error').unlink()

    # Refuse unowned schedulers and damaged managed blocks without rewriting.
    for content in (
        '* * * * * php artisan schedule:run\n',
        '@reboot php artisan schedule:work\n',
        '# BEGIN infra-scripts laravel-scheduler\n',
        '# END infra-scripts laravel-scheduler\n',
        installed + installed,
        '# BEGIN infra-scripts laravel-scheduler\n' + installed,
    ):
        table.write_text(content)
        run(expected=1)
        assert table.read_text() == content
        assert writes.read_bytes() == writes_before

    # A failed install retains the existing table and a recovery backup.
    table.write_text(original)
    (work / 'install-error').touch()
    backups_before = backup_files()
    run(expected=23)
    assert table.read_text() == original
    new_backup = (backup_files() - backups_before).pop()
    assert new_backup.read_text() == original
    record = json.loads((state / 'runs/laravel-scheduler-site.json').read_text())
    assert record['result'] == 'failed' and record['exit_code'] == 23
    assert not list((state / 'runs').glob('.laravel-scheduler.*'))

print('Laravel scheduler crontab preservation, reruns, backups and failure checks passed.')
PY

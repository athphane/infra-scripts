#!/usr/bin/env bash
# Exercise real history helpers in an isolated copy; never provision the host.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

repo = Path(sys.argv[1])

with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    scripts = work / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)

    # Only the isolated fixture bypasses root/platform checks. Never modify or
    # execute provisioning actions on the developer's machine.
    with (scripts / 'common.sh').open('a') as file:
        file.write('\nrequire_root() { :; }\n')

    environment = dict(os.environ, INFRA_STATE_DIR=str(work / 'state'))
    records = work / 'state/runs'
    prefix = 'source "$1/common.sh"\n'

    def run(body, expected=0):
        result = subprocess.run(
            ['bash', '-c', prefix + body, 'test', str(scripts)],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode == expected, result
        return result

    def record(name='install-nginx'):
        return json.loads((records / f'{name}.json').read_text())

    def status(*arguments):
        result = subprocess.run(
            ['bash', str(scripts / 'status.sh'), *arguments],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode == 0, result
        return result.stdout

    assert 'No run history' in status()
    assert json.loads(status('--json')) == []
    assert not records.exists()

    metadata = 'quote" slash\\ tab\t newline\n control\x01'
    environment['TEST_METADATA'] = metadata
    run('run_start install-nginx server "$TEST_METADATA"')
    first = record()
    assert first['result'] == 'succeeded'
    assert first['exit_code'] == 0
    assert first['last_success_at'] == first['finished_at']
    assert first['options'] == [metadata]
    assert len(first['code_sha256']) == 64
    assert first['target'] == 'server'

    # A rerun reports history, executes, and retains earlier success on failure.
    result = run('run_start install-nginx server\nfalse', expected=1)
    assert 'Previous run: succeeded' in result.stdout
    failed = record()
    assert failed['result'] == 'failed'
    assert failed['last_success_at'] == first['last_success_at']
    assert failed['exit_code'] == 1

    run('run_start install-php 8.4 "require_all=true"')
    run('run_start install-php 8.5')
    run('run_start setup mysql')
    run('run_start setup docker')
    run('run_start install-docker admin')
    run('run_start site app.example.com')
    run('run_start site other.example.com')
    assert record('install-php-8.4')['options'] == ['require_all=true']
    assert record('install-php-8.5')['target'] == '8.5'
    assert record('setup-mysql')['target'] == 'mysql'
    assert record('setup-docker')['target'] == 'docker'
    assert record('install-docker-admin')['target'] == 'admin'
    assert record('site-other.example.com')['target'] == 'other.example.com'

    run('run_start doctor server')
    doctor_success = record('doctor')['last_success_at']
    run('run_start doctor server\nexit 2', expected=2)
    assert record('doctor')['result'] == 'warnings'
    assert record('doctor')['last_success_at'] == doctor_success

    # Existing cleanup runs on success/failure and can itself fail the run.
    cleanup_file = work / 'cleaned'
    environment['CLEANUP_FILE'] = str(cleanup_file)
    run('''run_start install-nginx server
run_cleanup() { touch "$CLEANUP_FILE"; }
exit 7''', expected=7)
    assert cleanup_file.exists()
    assert record()['exit_code'] == 7
    run('''run_start install-nginx server
run_cleanup() { false; touch "$CLEANUP_FILE.unreachable"; }''', expected=1)
    assert not Path(str(cleanup_file) + '.unreachable').exists()
    assert record()['result'] == 'failed'

    # Controlled signals finalize; SIGKILL leaves an honest incomplete marker.
    run('run_start install-nginx server\nkill -TERM $$', expected=143)
    assert record()['exit_code'] == 143
    run('run_start install-nginx server\nkill -INT $$', expected=130)
    assert record()['exit_code'] == 130
    run('run_start install-nginx server\nkill -KILL $$', expected=-signal.SIGKILL)
    assert record()['result'] == 'running'
    assert record()['exit_code'] is None
    assert record()['finished_at'] == ''
    assert record()['last_success_at'] == first['last_success_at']

    # Same-target contention must not overwrite the running owner's record.
    process = subprocess.Popen(
        ['bash', '-c', prefix + 'run_start install-nginx server\nread -r answer',
         'test', str(scripts)],
        env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True,
    )
    try:
        deadline = time.monotonic() + 5
        while True:
            current = record()
            if current['result'] == 'running' and current['code_sha256']:
                # SIGKILL left running too; probe the advisory lock directly.
                probe = subprocess.run(
                    ['flock', '-n', str(records / 'install-nginx.lock'), 'true'],
                    capture_output=True,
                )
                if probe.returncode != 0:
                    break
            assert time.monotonic() < deadline, 'Owner never acquired history lock'
            time.sleep(0.01)
        before = (records / 'install-nginx.json').read_bytes()
        result = run('run_start install-nginx server', expected=1)
        assert 'Another run is active' in result.stderr
        assert (records / 'install-nginx.json').read_bytes() == before
    finally:
        output, errors = process.communicate('continue\n', timeout=5)
        assert process.returncode == 0, (output, errors)

    # Final-write failure cannot report success or hide the command's failure.
    result = run('''run_start install-nginx server
run_write_record() { return 1; }''', expected=1)
    assert 'unable to finalize run history' in result.stderr
    assert record()['result'] == 'running'
    run('''run_start install-nginx server
run_write_record() { return 1; }
exit 7''', expected=7)
    run('run_start install-nginx server')

    # Shared helper changes affect the fingerprint.
    before_checksum = record()['code_sha256']
    with (scripts / 'lib/packages.sh').open('a') as file:
        file.write('\n# A code revision\n')
    run('run_start install-nginx server')
    assert record()['code_sha256'] != before_checksum

    before_checksum = record()['code_sha256']
    with (scripts / 'lib/laravel-worker-preflight.php').open('a') as file:
        file.write('\n// A worker preflight revision\n')
    run('run_start install-nginx server')
    assert record()['code_sha256'] != before_checksum

    assert 'install-php-8.4' in status()
    assert 'History only' in status()
    assert len(json.loads(status('--json'))) == 9
    for path in records.glob('*'):
        assert stat.S_IMODE(path.stat().st_mode) == 0o600, path
    assert stat.S_IMODE(records.stat().st_mode) == 0o700
    assert stat.S_IMODE(records.parent.stat().st_mode) == 0o700

    # A real installer starts tracking before its first package operation fails.
    with (scripts / 'lib/packages.sh').open('a') as file:
        file.write('''
require_ubuntu() { :; }
dpkg() { echo amd64; }
refresh_packages() { return 19; }
''')
    result = subprocess.run(
        ['bash', str(scripts / 'install-nodejs.sh')],
        env=environment, text=True, capture_output=True,
    )
    assert result.returncode == 19, result
    assert record('install-nodejs')['result'] == 'failed'
    assert record('install-nodejs')['exit_code'] == 19

    # Invalid usage creates no record and does not install/modify anything.
    before = sorted(records.iterdir())
    for installer in scripts.glob('install-*.sh'):
        result = subprocess.run(
            ['bash', str(installer), 'unexpected', '--invalid'],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode != 0 and 'Usage:' in result.stderr, result
    assert sorted(records.iterdir()) == before

    # Refuse unsafe paths and fail before the caller's work when history fails.
    (records / 'https-bad.example.com.json').symlink_to(work / 'victim')
    run('run_start https bad.example.com', expected=1)
    assert not (work / 'victim').exists()
    environment['INFRA_STATE_DIR'] = str(work / 'linked')
    (work / 'linked').symlink_to(work / 'state', target_is_directory=True)
    run('run_start install-nginx server', expected=1)
    environment['INFRA_STATE_DIR'] = str(work / 'not-a-directory')
    (work / 'not-a-directory').write_text('blocked')
    run('run_start install-nginx server\ntouch "$CLEANUP_FILE.unreachable"', expected=1)
    assert not Path(str(cleanup_file) + '.unreachable').exists()

    # Site-user deployments log to their caller rather than root-owned history.
    entrypoints = {
        path.stem for path in (repo / 'scripts').glob('*.sh')
        if path.stem not in {'common', 'status', 'deploy-laravel'}
    }
    for name in entrypoints:
        source = (repo / 'scripts' / f'{name}.sh').read_text()
        assert f'run_start {name} ' in source, name

print('Run history lifecycle, locking, permissions, status, and integration checks passed.')
PY

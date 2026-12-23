#!/usr/bin/env bash
# Exercise transfer files, confirmation and failure handling without a database.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import gzip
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
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')
    entry = scripts / 'mysql-backup.sh'
    # Only the isolated fixture accepts piped confirmation instead of a TTY.
    entry.write_text(entry.read_text().replace('[[ -t 0 ]]', 'true'))
    mocks = work / 'bin'
    mocks.mkdir()
    events = work / 'events.jsonl'
    payload = b'CREATE TABLE posts (id INT);\nINSERT INTO posts VALUES (42);\n'

    def executable(path, body):
        path.write_text('#!/usr/bin/env python3\n' + body)
        path.chmod(0o755)

    executable(mocks / 'mysql', '''import json, os, pathlib, sys
root = pathlib.Path(os.environ['TEST_ROOT'])
arguments = sys.argv[1:]
query = arguments[arguments.index('--execute') + 1] if '--execute' in arguments else None
with (root / 'events.jsonl').open('a') as stream:
    stream.write(json.dumps({'program': 'mysql', 'arguments': arguments, 'query': query}) + '\\n')
if query is not None:
    if 'VERSION()' in query: print(os.environ.get('MOCK_VERSION', '8.4.6'))
    elif 'COUNT(*) FROM information_schema.SCHEMATA' in query: print(os.environ.get('MOCK_EXISTS', '1'))
    elif 'ENGINE <>' in query: print(os.environ.get('MOCK_ENGINES', '0'))
    elif 'DEFAULT_CHARACTER_SET_NAME' in query: print('utf8mb4\\tutf8mb4_0900_ai_ci')
    elif '@@hostname' in query: print('destination')
    else: print(os.environ.get('MOCK_OBJECTS', '0'))
else:
    data = sys.stdin.buffer.read()
    if '--database=app' in arguments:
        (root / 'import.sql').write_bytes(data)
        if os.environ.get('MOCK_IMPORT_FAIL'): sys.exit(19)
    else:
        with (root / 'destructive.sql').open('ab') as stream: stream.write(data)
''')
    executable(mocks / 'mysqldump', '''import json, os, pathlib, sys
root = pathlib.Path(os.environ['TEST_ROOT'])
with (root / 'events.jsonl').open('a') as stream:
    stream.write(json.dumps({'program': 'mysqldump', 'arguments': sys.argv[1:]}) + '\\n')
sys.stdout.write('CREATE TABLE posts (id INT);\\nINSERT INTO posts VALUES (42);\\n')
if os.environ.get('MOCK_DUMP_FAIL'): sys.exit(23)
''')
    environment = dict(os.environ, PATH=f'{mocks}:' + os.environ['PATH'],
                       TEST_ROOT=str(work), INFRA_STATE_DIR=str(work / 'state'))

    def run(action, path, *flags, answer='app\n', expected=0, database='app', **settings):
        result = subprocess.run(['bash', str(entry), action, database, str(path), *flags],
                                input=answer, text=True, capture_output=True,
                                env=dict(environment, **settings))
        assert result.returncode == expected, result
        return result

    def calls():
        return [json.loads(line) for line in events.read_text().splitlines()] if events.exists() else []

    def record():
        return json.loads((work / 'state/runs/mysql-backup-app.json').read_text())

    archive = work / 'app.sql.gz'
    for name in ('mysql', 'sys', 'information_schema', 'performance_schema', "app';DROP", '-app'):
        run('backup', archive, database=name, expected=1)
    assert not calls()

    # Failed dumps must never publish an archive, even though gzip succeeds.
    run('backup', archive, MOCK_DUMP_FAIL='1', expected=23)
    assert not archive.exists()
    assert not list(work.glob('.mysql-backup.*'))
    assert record()['result'] == 'failed'
    run('backup', archive, MOCK_ENGINES='1', expected=1)
    run('backup', archive, MOCK_EXISTS='0', expected=1)
    run('backup', archive, MOCK_VERSION='10.11.1-MariaDB', expected=1)
    assert not archive.exists()

    run('backup', archive)
    marker = work / 'state/mysql-backup-app.last'
    assert marker.read_text().strip() and marker.stat().st_mode & 0o777 == 0o600
    # A later restore and its safety dump must preserve the previous backup age.
    marker.write_text('2025-01-01T00:00:00Z\n')
    assert gzip.decompress(archive.read_bytes()) == payload
    assert archive.stat().st_mode & 0o777 == 0o600
    dump_arguments = [c['arguments'] for c in calls() if c['program'] == 'mysqldump'][-1]
    for flag in ('--single-transaction', '--routines', '--events', '--triggers',
                 '--set-gtid-purged=OFF', '--skip-databases', '--no-tablespaces'):
        assert flag in dump_arguments
    assert dump_arguments[0] == '--no-defaults'
    original = archive.read_bytes()
    run('backup', archive, expected=1)
    assert archive.read_bytes() == original

    link = work / 'link.sql.gz'
    link.symlink_to(archive)
    run('backup', link, expected=1)
    run('restore', link, expected=1)
    run('restore', archive, MOCK_OBJECTS='2', expected=1)
    run('restore', archive, answer='wrong\n', expected=1)
    run('restore', archive, answer='', expected=1)
    assert not (work / 'import.sql').exists()
    assert not (work / 'destructive.sql').exists()

    broken = work / 'broken.sql.gz'
    broken.write_bytes(original[:-5])
    run('restore', broken, '--replace', MOCK_OBJECTS='2', expected=1)
    empty = work / 'empty.sql.gz'
    empty.write_bytes(gzip.compress(b''))
    run('restore', empty, expected=1)
    assert not (work / 'destructive.sql').exists()

    # A normal restore selects B's database and leaves account/grant SQL alone.
    run('restore', archive)
    assert (work / 'import.sql').read_bytes() == payload
    assert not (work / 'destructive.sql').exists()
    assert not list((work / 'state/runs').glob('.mysql-restore.*'))
    assert record()['result'] == 'succeeded'

    # Replacement is gated, and a failed safety dump cannot reach DROP.
    before = len(calls())
    run('restore', archive, '--replace', answer='wrong\n', expected=1, MOCK_OBJECTS='2')
    assert not any(c['program'] == 'mysqldump' for c in calls()[before:])
    run('restore', archive, '--replace', MOCK_OBJECTS='2', MOCK_DUMP_FAIL='1', expected=23)
    assert not (work / 'destructive.sql').exists()
    assert not list((work / 'state/backups').glob('*.sql.gz'))

    result = run('restore', archive, '--replace', MOCK_OBJECTS='2')
    snapshots = list((work / 'state/backups').glob('*.sql.gz'))
    assert len(snapshots) == 1
    assert marker.read_text().strip() == '2025-01-01T00:00:00Z'
    assert gzip.decompress(snapshots[0].read_bytes()) == payload
    assert snapshots[0].stat().st_mode & 0o777 == 0o600
    sql = (work / 'destructive.sql').read_text()
    assert 'DROP DATABASE `app`;' in sql
    assert 'CREATE DATABASE `app` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;' in sql
    assert 'USER' not in sql and 'GRANT' not in sql
    assert 'Backup saved' in result.stdout

    run('restore', archive, MOCK_IMPORT_FAIL='1', expected=1)
    assert record()['result'] == 'failed'
    assert snapshots[0].exists()
    assert not list((work / 'state/runs').glob('.mysql-restore.*'))

    # Client config paths are first arguments, and credentials never enter argv.
    defaults = work / 'client.cnf'
    defaults.write_text('[client]\nuser=root\npassword=private-secret\n')
    defaults.chmod(0o644)
    run('backup', work / 'config.sql.gz', '--defaults-file', str(defaults), expected=1)
    defaults.chmod(0o600)
    result = run('backup', work / 'config.sql.gz', '--defaults-file', str(defaults))
    assert 'private-secret' not in result.stdout + result.stderr + events.read_text()
    assert calls()[-1]['arguments'][0] == f'--defaults-file={defaults}'
    assert 'private-secret' not in json.dumps(record())

print('MySQL backup/restore file safety, confirmation, snapshots, authentication and failures passed.')
PY

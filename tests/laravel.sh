#!/usr/bin/env bash
# Isolated orchestration tests: no users, services, databases, or network access.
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
    home = work / 'home'
    base = work / 'site'
    events = work / 'events'
    state = work / 'state'

    # Only the copied fixture bypasses privilege/terminal checks and redirects
    # absolute server paths. The production entry point retains all checks.
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')
    entry = scripts / 'laravel.sh'
    text = entry.read_text()
    text = text.replace('[[ -t 0 ]]', 'true')
    text = text.replace('base=/srv/www/$host', f'base={base}')
    text = text.replace('PATH=/usr/local/bin:/usr/bin:/bin', f'PATH={mocks}:/usr/bin:/bin')
    entry.write_text(text)

    def executable(path, body):
        path.write_text('#!/bin/bash\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    executable(scripts / 'site.sh', f'''
mkdir -p '{base}/public' '{base}/tmp/sessions' '{base}/logs' '{home}'
echo site >> '{events}'
''')
    executable(scripts / 'database.sh', f'''
echo database >> '{events}'
[[ ! -e '{work}/fail-database' ]]
''')
    executable(mocks / 'getent', f"echo 'site:x:1001:1001::{home}:/bin/bash'")
    executable(mocks / 'runuser', 'shift 3\nexec "$@"')
    executable(mocks / 'php-fpm8.4', ':')
    executable(mocks / 'git', f'''
echo git >> '{events}'
if [[ -e '{work}/fail-clone' ]]; then exit 23; fi
checkout="${{@: -1}}"
mkdir -p "$checkout/.git" "$checkout/public" "$checkout/storage"
touch "$checkout/artisan"
printf '{{}}' > "$checkout/composer.json"
echo example > "$checkout/.env.example"
''')

    environment = dict(os.environ, PATH=f'{mocks}:' + os.environ['PATH'],
                       INFRA_STATE_DIR=str(state))
    arguments = ['example.com', 'site', 'owner/repo', '8.4']

    def run(answer='continue\n', expected=0, args=None):
        result = subprocess.run(['bash', str(entry), *(args or arguments)],
                                input=answer, text=True, capture_output=True,
                                env=environment)
        assert result.returncode == expected, result
        return result

    def history():
        return json.loads((state / 'runs/laravel-example.com.json').read_text())

    run(expected=1, args=['example.com', 'bad-user', 'owner/repo', '8.4'])
    run(expected=1, args=['example.com', 'site', 'https://github.com/o/r', '8.4'])
    assert not events.exists()

    # Stopping at the gate creates exactly one site/key, but no clone/database.
    result = run(answer='stop\n', expected=1)
    assert events.read_text().splitlines() == ['site']
    key = home / '.ssh/infra_deploy_ed25519'
    original_key = key.read_bytes()
    assert original_key.decode() not in result.stdout
    assert (home / '.ssh/infra_deploy_ed25519.pub').read_text().strip() in result.stdout
    assert key.stat().st_mode & 0o777 == 0o600
    ssh_config = (home / '.ssh/config').read_text()
    assert 'Host github.com' in ssh_config
    assert f'IdentityFile "{key}"' in ssh_config
    assert 'StrictHostKeyChecking ask' in ssh_config
    assert history()['result'] == 'failed'

    # Clone failures preserve the key and do not create a database.
    (work / 'fail-clone').touch()
    run(expected=23)
    assert events.read_text().splitlines() == ['site', 'git']
    assert key.read_bytes() == original_key
    (work / 'fail-clone').unlink()

    # Resume completes, with no root-created application files or .env changes.
    result = run()
    assert events.read_text().splitlines() == ['site', 'git', 'git', 'database']
    assert (base / 'artisan').exists()
    assert (base / 'tmp/sessions').is_dir()
    assert not (base / '.env').exists()
    assert history()['result'] == 'succeeded'
    assert 'DB_PASSWORD' not in result.stdout

    # Finished reruns neither prompt nor overwrite application files.
    (base / 'artisan').write_text('deployed')
    before = events.read_text()
    run(answer='')
    assert events.read_text() == before
    assert (base / 'artisan').read_text() == 'deployed'
    run(expected=1, args=['example.com', 'site', 'other/repo', '8.4'])

    # A partial database failure cannot be silently retried on resume.
    checkpoint = state / 'laravel/example.com'
    (checkpoint / 'database.done').unlink()
    (checkpoint / 'database.started').unlink()
    (work / 'fail-database').touch()
    run(expected=1)
    before = events.read_text()
    result = run(expected=1)
    assert 'Database creation was interrupted' in result.stderr
    assert events.read_text() == before

print('Laravel bootstrap orchestration checks passed.')
PY

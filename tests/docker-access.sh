#!/usr/bin/env bash
# Exercise real Unix-socket ACLs and restart hooks in temporary directories.
# Account lookups, Docker and systemd are mocked; no sudo or daemon is needed.
# Requires Python 3, jq and acl (setfacl/getfacl).
set -euo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd)

python3 - "$repo_dir" <<'PY'
import json
import os
from pathlib import Path
import shlex
import shutil
import socket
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
    runtime_root = work / 'run/user'
    runtime = runtime_root / '1001'
    runtime.mkdir(parents=True, mode=0o700)
    owner = work / 'owner'
    admin = work / 'admin'
    owner.mkdir()
    admin.mkdir()
    calls = work / 'calls'
    daemon_mode = work / 'daemon-mode'
    contexts = admin / 'contexts.json'
    contexts.write_text(json.dumps({'current': 'default', 'endpoints': {}}))
    dropins = owner / '.config/systemd/user/docker.service.d'
    dropins.mkdir(parents=True)
    unrelated = dropins / 'other.conf'
    unrelated.write_text('[Service]\nEnvironment=EXISTING=yes\n')

    def mock(name, source):
        path = mocks / name
        path.write_text('#!/usr/bin/env python3\n' + source)
        path.chmod(0o755)

    # The sandbox maps only our own UID; use it for the real named ACL entry.
    admin_uid = os.getuid()
    accounts = {'owner': (1001, str(owner)), 'admin': (admin_uid, str(admin))}
    mock('getent', f'''import sys
accounts = {accounts!r}
name = sys.argv[-1]
if name not in accounts:
    sys.exit(2)
uid, home = accounts[name]
print(f'{{name}}:x:{{uid}}:{{uid}}::{{home}}:/bin/bash')
''')
    mock('id', f'import sys\nprint({accounts!r}[sys.argv[-1]][0])\n')
    mock('stat', f'''import sys
homes = {{{str(owner)!r}: 1001, {str(admin)!r}: {admin_uid}}}
print(homes[sys.argv[-1]])
''')
    mock('runuser', 'import os, sys\nos.execvp(sys.argv[4], sys.argv[4:])\n')
    mock('systemctl', f'''from pathlib import Path
import sys
args = sys.argv[1:]
with Path({str(calls)!r}).open('a') as log:
    log.write('systemctl ' + ' '.join(args) + '\\n')
if 'show' in args:
    print('notify')
''')
    mock('docker', f'''from pathlib import Path
import json
import os
import sys
args = sys.argv[1:]
with Path({str(calls)!r}).open('a') as log:
    log.write(os.environ['USER'] + ' docker ' + ' '.join(args) + '\\n')
path = Path({str(contexts)!r})
data = json.loads(path.read_text())
if args[0] == '--host':
    mode = Path({str(daemon_mode)!r})
    print('["name=seccomp"]' if mode.exists() else '["name=rootless"]')
elif args[:2] == ['context', 'inspect']:
    endpoint = data['endpoints'].get(args[2])
    if endpoint is None:
        sys.exit(1)
    print(endpoint)
elif args[:2] == ['context', 'create']:
    assert os.environ['USER'] == 'admin'
    data['endpoints'][args[2]] = args[-1].removeprefix('host=')
    path.write_text(json.dumps(data))
elif args[:2] == ['context', 'use']:
    data['current'] = args[2]
    path.write_text(json.dumps(data))
elif args[0] == '--context':
    assert os.environ['USER'] == 'admin' and args[2:] == ['ps']
    assert data['endpoints'][args[1]] == {('unix://' + str(runtime / 'docker.sock'))!r}
else:
    raise AssertionError(args)
''')

    # Redirect only the copied workflow's account/runtime boundaries.
    script = scripts / 'docker-access.sh'
    source = script.read_text().replace('/run/user/', str(runtime_root) + '/')
    source = source.replace('PATH=/usr/local/bin:/usr/bin:/bin',
                            f'PATH={mocks}:/usr/local/bin:/usr/bin:/bin')
    script.write_text(source)
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\nrun_start() { :; }\n')
    environment = dict(os.environ, PATH=f'{mocks}:' + os.environ['PATH'])

    def run(*args, expected=0):
        result = subprocess.run(['bash', str(script), *args], env=environment,
                                text=True, capture_output=True)
        assert result.returncode == expected, result
        return result

    def acl(path):
        return subprocess.check_output(['getfacl', '-cpn', str(path)], text=True)

    def listen():
        server = socket.socket(socket.AF_UNIX)
        server.bind(str(runtime / 'docker.sock'))
        os.chmod(runtime / 'docker.sock', 0o660)
        return server

    # Reject invalid targets and a missing daemon before writing any grants.
    run('owner', 'admin', '--invalid', expected=1)
    run('owner', 'owner', expected=1)
    run('owner', 'root', expected=1)
    run('missing', 'admin', expected=1)
    run('owner', 'admin', expected=1)
    dropin = dropins / '90-infra-admin-admin.conf'
    assert not dropin.exists()

    with listen():
        daemon_mode.touch()
        run('owner', 'admin', expected=1)
        assert not dropin.exists() and f'user:{admin_uid}:' not in acl(runtime)
        daemon_mode.unlink()

        run('owner', 'admin')
        assert f'user:{admin_uid}:--x' in acl(runtime)
        assert f'user:{admin_uid}:rw-' in acl(runtime / 'docker.sock')
        assert 'other::---' in acl(runtime)
        assert 'other::---' in acl(runtime / 'docker.sock')
        saved = dropin.read_text()
        assert unrelated.read_text() == '[Service]\nEnvironment=EXISTING=yes\n'
        data = json.loads(contexts.read_text())
        assert data['current'] == 'default'
        assert data['endpoints']['rootless-owner'] == 'unix://' + str(runtime / 'docker.sock')

        # Reruns select only when requested and preserve matching drop-ins.
        run('owner', 'admin', '--use')
        assert json.loads(contexts.read_text())['current'] == 'rootless-owner'
        assert dropin.read_text() == saved
        assert not list(dropins.glob('*.backup.*'))

        dropin.write_text('[Service]\n# Previous managed settings\n')
        run('owner', 'admin')
        backups = list(dropins.glob('*.backup.*'))
        assert len(backups) == 1
        assert backups[0].read_text() == '[Service]\n# Previous managed settings\n'

        # A conflicting context must fail before ACLs or systemd are changed.
        data = json.loads(contexts.read_text())
        data['endpoints']['rootless-owner'] = 'ssh://another-host'
        contexts.write_text(json.dumps(data))
        saved_calls = calls.read_text()
        result = run('owner', 'admin', expected=1)
        assert 'already points elsewhere' in result.stderr
        new_calls = calls.read_text()[len(saved_calls):]
        assert 'daemon-reload' not in new_calls and dropin.read_text() == saved

    # Recreate both the runtime directory and socket, as after a reboot. Execute
    # the actual generated startup commands to prove permissions are restored.
    (runtime / 'docker.sock').unlink()
    runtime.rmdir()
    runtime.mkdir(mode=0o700)
    with listen():
        assert f'user:{admin_uid}:' not in acl(runtime / 'docker.sock')
        for line in dropin.read_text().splitlines():
            if line.startswith('ExecStartPost='):
                command = line.split('=', 1)[1].removeprefix('-')
                subprocess.run(shlex.split(command.replace('%t', str(runtime))), check=True)
        assert f'user:{admin_uid}:--x' in acl(runtime)
        assert f'user:{admin_uid}:rw-' in acl(runtime / 'docker.sock')

    log = calls.read_text()
    assert 'daemon-reload' in log
    assert not any(word in log for word in (' restart ', ' stop ', ' start '))

print('Docker access ACLs, restart restoration, context guards and reruns passed.')
PY

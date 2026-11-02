#!/usr/bin/env bash
# Test real key/config handling and Git metadata without contacting GitHub.
set -euo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
helper = repo / 'scripts/lib/github-deploy.py'
spec = importlib.util.spec_from_file_location('github_deploy', helper)
module = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(module)

for remote in ('git@github.com:owner/repo.git', 'https://github.com/owner/repo.git',
               'ssh://git@github.com/owner/repo.git', 'https://github.com/owner/repo',
               'git@github.com-iuser_3:owner/repo.git'):
    assert module.github_repository(remote) == 'owner/repo'
for remote in ('https://git.example.com/owner/repo.git', 'git@example.com:owner/repo',
               'https://github.com/owner/repo?bad', 'git@github.com:owner/..',
               'git@github.com-evil.example:owner/repo.git',
               'git@github.com-iuser_bad:owner/repo.git'):
    try:
        module.github_repository(remote)
    except ValueError:
        pass
    else:
        raise AssertionError(remote)

with tempfile.TemporaryDirectory() as temporary:
    home = Path(temporary)
    ssh = home / '.ssh'
    ssh.mkdir(mode=0o700)
    config = ssh / 'config'
    original = 'User original\nHost internal\n    HostName internal.example.com\n    Port 2222\n'
    config.write_text(original)
    key = ssh / 'github_deploy'
    checkout = home / 'checkout'
    subprocess.run(['git', 'init', '-q', str(checkout)], check=True)
    git = ['git', '-C', str(checkout)]
    subprocess.run([*git, 'remote', 'add', 'origin', 'https://github.com/owner/repo.git'], check=True)
    subprocess.run([*git, 'config', 'core.sshCommand', 'ssh -F /dev/null -i old-key'], check=True)
    environment = dict(os.environ, HOME=str(home))

    def run(expected=0):
        result = subprocess.run(['python3', str(helper), 'checkout', str(key), str(checkout)],
                                env=environment, text=True, capture_output=True)
        assert result.returncode == expected, result
        return result

    result = run()
    assert 'PRIVATE KEY' not in result.stdout
    assert config.read_text().endswith(original)
    assert len(list(ssh.glob('config.infra-backup-*'))) == 1
    assert subprocess.check_output([*git, 'remote', 'get-url', 'origin'], text=True).strip() == 'git@github.com:owner/repo.git'
    assert subprocess.run([*git, 'config', '--get', 'core.sshCommand'], capture_output=True).returncode == 1
    assert key.stat().st_mode & 0o777 == 0o600
    assert config.stat().st_mode & 0o777 == 0o600
    saved_key = key.read_bytes()
    saved_config = config.read_bytes()
    run()
    assert key.read_bytes() == saved_key
    assert config.read_bytes() == saved_config
    assert len(list(ssh.glob('config.infra-backup-*'))) == 1

    # OpenSSH itself confirms correct key selection and unchanged other hosts.
    def options(host):
        output = subprocess.check_output(['ssh', '-F', str(config), '-G', host], text=True,
                                         stderr=subprocess.DEVNULL)
        return dict(line.split(' ', 1) for line in output.splitlines())

    github = options('github.com')
    assert github['user'] == 'git'
    assert github['identityfile'] == str(key)
    assert github['identitiesonly'] == 'yes'
    assert github['stricthostkeychecking'] == 'ask'
    internal = options('internal')
    assert internal['hostname'] == 'internal.example.com'
    assert internal['port'] == '2222' and internal['user'] == 'original'
    assert options('another-host')['user'] == 'original'

    # Reject another provider before changing keys, config or its remote.
    subprocess.run([*git, 'remote', 'set-url', 'origin', 'https://git.example.com/owner/repo'], check=True)
    run(expected=1)
    assert config.read_bytes() == saved_config
    subprocess.run([*git, 'remote', 'set-url', 'origin', 'git@github.com:owner/repo.git'], check=True)

    # An incomplete key pair is never silently replaced.
    public = Path(str(key) + '.pub')
    public.unlink()
    run(expected=1)
    assert key.read_bytes() == saved_key
    assert config.read_bytes() == saved_config

    # Exercise the actual shell workflow against isolated accounts and a mocked
    # network probe. No sudo, server changes or GitHub requests are performed.
    workflow = home / 'workflow'
    scripts = workflow / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)
    account = workflow / 'account'
    account.mkdir()
    project = account / 'project'
    real_git = shutil.which('git')
    subprocess.run([real_git, 'init', '-q', str(project)], check=True)
    project_git = [real_git, '-C', str(project)]
    subprocess.run([*project_git, 'remote', 'add', 'origin', 'https://github.com/owner/repo.git'], check=True)
    # Reproduce the migrated profile.mv origin: it must be accepted without
    # relying on an old user's SSH config, and stay unchanged until confirmation.
    legacy_remote = 'git@github.com-iuser_3:owner/repo.git'
    subprocess.run([*project_git, 'remote', 'set-url', 'origin', legacy_remote], check=True)
    subprocess.run([*project_git, 'config', 'core.sshCommand', 'ssh -i previous-key'], check=True)
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')

    mocks = workflow / 'bin'
    mocks.mkdir()
    probe = workflow / 'probe'
    failure = workflow / 'auth-failure'

    def mock(name, contents):
        path = mocks / name
        path.write_text('#!/usr/bin/env python3\n' + contents)
        path.chmod(0o755)

    mock('getent', f'print("account:x:1001:1001::{account}:/bin/bash")\n')
    mock('runuser', 'import os, sys\nos.execvp(sys.argv[4], sys.argv[4:])\n')
    mock('git', f'''import os, sys
from pathlib import Path
if 'ls-remote' in sys.argv:
    Path({str(probe)!r}).write_text('probe called')
    if Path({str(failure)!r}).exists():
        sys.exit(23)
    print('0123456789abcdef HEAD')
else:
    os.execv({real_git!r}, [{real_git!r}, *sys.argv[1:]])
''')
    entry = scripts / 'github-deploy.sh'
    text = entry.read_text().replace('PATH=/usr/local/bin:/usr/bin:/bin',
                                    f'PATH={mocks}:/usr/local/bin:/usr/bin:/bin')
    entry.write_text(text)
    workflow_env = dict(os.environ, PATH=str(mocks) + ':' + os.environ['PATH'],
                        INFRA_STATE_DIR=str(workflow / 'state'))
    command = ['bash', str(entry), str(project)]
    account_key = account / '.ssh/github_deploy'
    account_config = account / '.ssh/config'

    # A real terminal is required before creating anything in production.
    rejected = subprocess.run(command, input='', text=True, capture_output=True, env=workflow_env)
    assert rejected.returncode == 1 and 'Run interactively' in rejected.stderr
    assert not account_key.exists()
    entry.write_text(text.replace('[[ -t 0 ]]', 'true'))

    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True, env=workflow_env)
    try:
        while True:
            line = process.stdout.readline()
            assert line, 'Workflow ended before displaying the public key'
            if line.startswith('Public key: '):
                break
        assert process.poll() is None, 'Workflow did not wait for confirmation'
        assert account_key.exists()
        assert not account_config.exists() and not probe.exists()
        workflow_key = account_key.read_bytes()
        output, errors = process.communicate('stop\n', timeout=10)
        assert process.returncode == 1, (output, errors)
    finally:
        if process.poll() is None:
            process.kill()
            process.communicate()

    assert not account_config.exists() and not probe.exists()
    assert subprocess.check_output([*project_git, 'config', '--get', 'remote.origin.url'], text=True).strip() == legacy_remote
    assert subprocess.check_output([*project_git, 'config', 'core.sshCommand'], text=True).strip() == 'ssh -i previous-key'

    closed = subprocess.run(command, input='', text=True, capture_output=True, env=workflow_env)
    assert closed.returncode == 1 and 'Input closed' in closed.stderr
    assert account_key.read_bytes() == workflow_key
    assert not probe.exists()

    # Authentication failures stay failures; retrying reuses the same key.
    failure.touch()
    failed = subprocess.run(command, input='continue\n', text=True, capture_output=True, env=workflow_env)
    assert failed.returncode == 23 and probe.exists(), failed
    assert 'access is ready' not in failed.stdout
    failure.unlink()
    success = subprocess.run(command, input='continue\n', text=True, capture_output=True, env=workflow_env)
    assert success.returncode == 0 and 'access is ready' in success.stdout, success
    assert account_key.read_bytes() == workflow_key
    assert account_config.exists()
    assert subprocess.check_output([*project_git, 'config', '--get', 'remote.origin.url'], text=True).strip() == 'git@github.com:owner/repo.git'

print('GitHub key reuse, native SSH config, confirmation gate, cancellation and access checks passed.')
PY

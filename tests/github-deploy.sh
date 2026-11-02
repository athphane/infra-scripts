#!/usr/bin/env bash
# Test real key/config handling and Git metadata without contacting GitHub.
set -euo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import importlib.util
import os
from pathlib import Path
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
               'ssh://git@github.com/owner/repo.git', 'https://github.com/owner/repo'):
    assert module.github_repository(remote) == 'owner/repo'
for remote in ('https://git.example.com/owner/repo.git', 'git@example.com:owner/repo',
               'https://github.com/owner/repo?bad', 'git@github.com:owner/..'):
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

print('GitHub deploy key reuse, native SSH configuration, host scoping and Git remote checks passed.')
PY

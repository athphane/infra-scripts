"""Configure GitHub SSH access as the Linux account that owns the key."""

from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit


BEGIN = '# BEGIN infra-scripts GitHub deploy key'
END = '# END infra-scripts GitHub deploy key'


def github_repository(remote):
    if remote.startswith(('https://', 'ssh://')):
        url = urlsplit(remote)
        ports = (None, 443) if url.scheme == 'https' else (None, 22)
        users = (None,) if url.scheme == 'https' else (None, 'git')
        if (url.hostname != 'github.com' or url.port not in ports
                or url.query or url.fragment or url.password or url.username not in users):
            raise ValueError('Only GitHub remotes are supported by this command.')
        repository = url.path.lstrip('/')
    else:
        # Older deployments used per-key aliases such as github.com-iuser_3.
        # Recognize that specific format, without accepting lookalike domains.
        match = re.fullmatch(r'git@github\.com(?:-iuser_[0-9]+)?:(.+)', remote)
        if not match:
            raise ValueError('Expected a GitHub HTTPS or SSH origin remote.')
        repository = match[1]

    repository = repository.removesuffix('.git')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+', repository):
        raise ValueError('Unsupported GitHub repository name.')
    if repository.rsplit('/', 1)[1] in ('.', '..'):
        raise ValueError('Invalid repository name.')
    return repository


def prepare_key(key):
    home = Path.home()
    ssh = home / '.ssh'
    if ssh.is_symlink() or (ssh / 'config').is_symlink():
        raise ValueError('Refusing symlinked SSH directory or config.')
    if not re.fullmatch(r'/[A-Za-z0-9/_.-]+', str(key)):
        raise ValueError('Key path must be absolute and contain no spaces or SSH tokens.')

    ssh.mkdir(mode=0o700, exist_ok=True)
    ssh.chmod(0o700)
    public = Path(str(key) + '.pub')
    if key.is_symlink() or public.is_symlink():
        raise ValueError('Refusing symlinked deploy keys.')
    if not key.exists() and not public.exists():
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '',
                        '-f', str(key), '-C', 'GitHub deployment'], check=True)
    if not key.is_file() or not public.is_file():
        raise ValueError('Both the existing private key and its .pub file are required.')
    key.chmod(0o600)
    subprocess.run(['ssh-keygen', '-l', '-f', str(public)], check=True, stdout=subprocess.DEVNULL)
    return public.read_text().strip()


def configure(key):
    public = prepare_key(key)
    ssh = Path.home() / '.ssh'
    config = ssh / 'config'

    original = config.read_text() if config.exists() else ''
    if (original.count(BEGIN) != original.count(END) or original.count(BEGIN) > 1
            or (BEGIN in original and original.index(BEGIN) > original.index(END))):
        raise ValueError('Malformed managed GitHub SSH configuration block.')
    remaining = re.sub(re.escape(BEGIN) + r'\n.*?' + re.escape(END) + r'\n?',
                       '', original, flags=re.DOTALL)
    # Restore Host * before original top-level defaults so their scope remains
    # unchanged. Specific GitHub values precede those defaults, per OpenSSH rules.
    block = (
        f'{BEGIN}\n'
        'Host github.com\n'
        '    HostName github.com\n'
        '    User git\n'
        f'    IdentityFile "{key}"\n'
        '    IdentitiesOnly yes\n'
        '    StrictHostKeyChecking ask\n'
        'Host *\n'
        f'{END}\n'
    )
    updated = block + remaining
    if updated != original:
        if config.exists():
            backup = ssh / f'config.infra-backup-{time.time_ns()}'
            shutil.copy2(config, backup)
            backup.chmod(0o600)
        with tempfile.NamedTemporaryFile(mode='w', dir=ssh, delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(updated)
        try:
            temporary.chmod(0o600)
            temporary.replace(config)
        finally:
            temporary.unlink(missing_ok=True)
    config.chmod(0o600)
    return public


def main():
    action = sys.argv[1]
    key = Path(sys.argv[2]).expanduser()
    checkout = None
    if action in ('prepare', 'checkout'):
        checkout = Path(sys.argv[3])
        remote = subprocess.check_output(
            ['git', '-C', str(checkout), 'remote', 'get-url', 'origin'], text=True,
        ).strip()
        repository = github_repository(remote)
    elif action != 'configure':
        raise ValueError('Unknown action.')

    if action == 'prepare':
        public = prepare_key(key)
        print(f'Repository: {repository}')
        print(f'GitHub deploy keys: https://github.com/{repository}/settings/keys')
        print(f'Public key: {public}')
        return

    public = configure(key)
    if checkout is not None:
        git = ['git', '-C', str(checkout)]
        subprocess.run([*git, 'remote', 'set-url', 'origin', f'git@github.com:{repository}.git'], check=True)
        override = subprocess.run([*git, 'config', '--local', '--get-all', 'core.sshCommand'],
                                  stdout=subprocess.DEVNULL)
        if override.returncode == 0:
            subprocess.run([*git, 'config', '--local', '--unset-all', 'core.sshCommand'], check=True)
        elif override.returncode != 1:
            raise ValueError('Could not inspect the checkout SSH command override.')
        print(f'Repository: {repository}')
    print(f'SSH config: {Path.home() / ".ssh/config"}')
    print(f'Public key: {public}')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f'Error: {error}', file=sys.stderr)
        sys.exit(1)

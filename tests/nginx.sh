#!/usr/bin/env bash
# Exercise installer decisions against a temporary filesystem and mocked tools.
# Never installs packages or changes host configuration/services.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
source = (repo / 'scripts/install-nginx.sh').read_text()

mocks = r'''
require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() {
    echo "install $*" >> "$TEST_ROOT/actions"
    if [[ $1 == nginx ]]; then
        mkdir -p "$TEST_ROOT/etc/nginx"
        echo 'package default' > "$TEST_ROOT/etc/nginx/nginx.conf"
        rm -f "$TEST_ROOT/etc/nginx/sites-enabled/example.com"
    fi
}
dpkg() { echo amd64; }
dpkg-query() {
    if [[ ${TEST_CASE:-} == modules ]]; then
        echo 'installed libnginx-mod-http-image-filter'
    else
        echo 'installed nginx'
    fi
}
apt-cache() {
    if [[ $1 == policy ]]; then
        echo 'Candidate: 1.30.6-1'
    elif [[ ${TEST_CASE:-} == wrong-origin ]]; then
        echo 'nginx | 1.30.6-1 | https://archive.ubuntu.com/ubuntu noble/main amd64 Packages'
    else
        echo 'nginx | 1.30.6-1 | https://nginx.org/packages/ubuntu noble/nginx amd64 Packages'
    fi
}
curl() { echo key > "${@: -1}"; }
gpg() {
    if [[ $* == *--show-keys* ]]; then
        echo 'pub:-:2048:1:KEY:'
        if [[ ${TEST_CASE:-} == bad-key ]]; then
            echo 'fpr:::::::::UNTRUSTED:'
        else
            echo 'fpr:::::::::573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62:'
        fi
    else
        cp "${@: -1}" "$4"
    fi
}
systemctl() { echo "systemctl $*" >> "$TEST_ROOT/actions"; }
getent() { echo 'www-data:x:33:33:www-data:/var/www:/usr/sbin/nologin'; }
'''

for case in ('fresh', 'existing', 'modules', 'bad-key', 'wrong-origin', 'invalid-config', 'invalid-after-install'):
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        for name in ('etc/apt/sources.list.d', 'etc/apt/preferences.d',
                     'usr/share/keyrings', 'root', 'run/systemd/system', 'usr/sbin'):
            (root / name).mkdir(parents=True)
        (root / 'etc/os-release').write_text('ID=ubuntu\nVERSION_CODENAME=noble\n')
        nginx = root / 'usr/sbin/nginx'
        nginx.write_text('''#!/usr/bin/env bash
printf 'nginx %s\\n' "$*" >> "$TEST_ROOT/actions"
if [[ ( $TEST_CASE == invalid-config || $TEST_CASE == invalid-after-install ) && $1 == -t ]]; then exit 1; fi
''')
        nginx.chmod(0o755)

        if case in ('existing', 'invalid-config'):
            (root / 'etc/nginx/sites-available').mkdir(parents=True)
            (root / 'etc/nginx/sites-enabled').mkdir()
            original = 'user www-data;\nhttp {\n include /etc/nginx/sites-enabled/*;\n}\n'
            (root / 'etc/nginx/nginx.conf').write_text(original)
            (root / 'etc/nginx/sites-available/example.com').write_text('site config')
            (root / 'etc/nginx/sites-enabled/example.com').symlink_to('../sites-available/example.com')

        script = source
        # Redirect every absolute host path before executing the real entry point.
        for prefix in ('/etc/', '/usr/sbin/', '/usr/share/', '/root/', '/run/'):
            script = script.replace(prefix, str(root) + prefix)
        # Existing configuration references the real runtime layout, as it would
        # on a server. Match that layout in this isolated copy of the script.
        if case in ('existing', 'invalid-config'):
            config = root / 'etc/nginx/nginx.conf'
            config.write_text(config.read_text().replace('/etc/', str(root) + '/etc/'))
            original = config.read_text()
        for name in ('common.sh', 'lib/packages.sh', 'lib/nginx.sh'):
            script = script.replace(f'"$(dirname "$0")/{name}"', f'"{repo}/scripts/{name}"')
        script = script.replace('[[ $# == 0 ]]', mocks + '\n[[ $# == 0 ]]', 1)
        result = subprocess.run(['bash', '-c', script], text=True, capture_output=True,
                                env={**os.environ, 'TEST_ROOT': str(root), 'TEST_CASE': case})
        actions_file = root / 'actions'
        actions = actions_file.read_text() if actions_file.exists() else ''
        success = case in ('fresh', 'existing')
        assert (result.returncode == 0) == success, (case, result.stdout, result.stderr)
        if success:
            assert 'systemctl restart nginx' in actions
            assert actions.index('nginx -t', actions.index('install nginx')) < actions.index('systemctl restart')
            assert 'systemctl is-active --quiet nginx' in actions
            config = (root / 'etc/nginx/nginx.conf').read_text()
            assert 'www-data' in config and 'sites-enabled/*' in config
            if case == 'existing':
                assert config == original
                assert (root / 'etc/nginx/sites-enabled/example.com').is_symlink()
                backups = list((root / 'root').glob('nginx-config.*'))
                assert (backups[0] / str(root).lstrip('/') / 'etc/nginx/nginx.conf').exists()
        else:
            if case != 'invalid-after-install':
                assert 'install nginx' not in actions, (case, actions)
            assert 'systemctl' not in actions
        if case == 'bad-key':
            assert not (root / 'etc/apt/sources.list.d/nginx.list').exists()
        print(f'NGINX {case}: passed')
PY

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
    if [[ ${*: -1} == infra-nginx-brotli ]]; then
        if [[ ${TEST_CASE:-} == *brotli* ]]; then
            echo 'installed infra-nginx-brotli'
        fi
        return
    fi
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

successful_cases = ('fresh', 'existing', 'existing-default', 'managed-default', 'managed-brotli')
protected_cases = ('named-default', 'custom-default-link', 'default-symlink',
                   'dangling-default-link', 'regular-default-link')
cases = (*successful_cases, *protected_cases, 'modules', 'bad-key', 'wrong-origin',
         'invalid-config', 'invalid-after-install', 'failed-brotli-build')

for case in cases:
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
        builder = root / 'brotli-builder.sh'
        builder.write_text('''#!/usr/bin/env bash
echo brotli-build >> "$TEST_ROOT/actions"
[[ $TEST_CASE != failed-brotli-build ]] || exit 17
touch "$2/infra-nginx-brotli.deb"
''')

        existing = case in (*successful_cases[1:], *protected_cases, 'invalid-config')
        default = root / 'etc/nginx/sites-available/default'
        enabled = root / 'etc/nginx/sites-enabled/default'
        site = root / 'etc/nginx/sites-available/example.com'

        if existing:
            (root / 'etc/nginx/sites-available').mkdir(parents=True)
            (root / 'etc/nginx/sites-enabled').mkdir()
            original = 'user www-data;\nhttp {\n include /etc/nginx/sites-enabled/*;\n}\n'
            (root / 'etc/nginx/nginx.conf').write_text(original)
            (root / 'etc/nginx/sites-available/example.com').write_text('site config')
            (root / 'etc/nginx/sites-enabled/example.com').symlink_to('../sites-available/example.com')

        if case in ('existing-default', 'managed-default', 'named-default'):
            name = 'example.com' if case == 'named-default' else '_'
            content = (f'server {{\n    listen 80 default_server;\n'
                       f'    server_name {name};\n    root /var/www/html;\n}}\n')
            if case == 'managed-default':
                content = ('server {\n    listen 80 default_server;\n'
                           '    server_name _;\n    return 444;\n}\n'
                           'server {\n    listen 443 ssl default_server;\n'
                           '    server_name _;\n    ssl_reject_handshake on;\n}\n')
            default.write_text(content)
            enabled.symlink_to('../sites-available/default')
        elif case == 'custom-default-link':
            enabled.symlink_to('../sites-available/example.com')
        elif case == 'default-symlink':
            default.symlink_to('example.com')
            enabled.symlink_to('../sites-available/default')
        elif case == 'dangling-default-link':
            enabled.symlink_to('../sites-available/missing')
        elif case == 'regular-default-link':
            enabled.write_text('custom configuration')

        original_default = default.read_bytes() if default.exists() else None
        original_link = os.readlink(enabled) if enabled.is_symlink() else None

        script = source
        # Redirect every absolute host path before executing the real entry point.
        for prefix in ('/etc/', '/usr/sbin/', '/usr/share/', '/root/', '/run/'):
            script = script.replace(prefix, str(root) + prefix)
        # Existing configuration references the real runtime layout, as it would
        # on a server. Match that layout in this isolated copy of the script.
        if existing:
            config = root / 'etc/nginx/nginx.conf'
            config.write_text(config.read_text().replace('/etc/', str(root) + '/etc/'))
            original = config.read_text()
        for name in ('common.sh', 'lib/packages.sh', 'lib/nginx-sites.sh', 'lib/nginx.sh'):
            script = script.replace(f'"$(dirname "$0")/{name}"', f'"{repo}/scripts/{name}"')
        script = script.replace('[[ $# == 0 ]]', mocks + '\n[[ $# == 0 ]]', 1)
        script = script.replace('"$(dirname "$0")/install-nginx-brotli.sh"', f'"{builder}"')
        result = subprocess.run(['bash', '-c', script], text=True, capture_output=True,
                                env={**os.environ, 'TEST_ROOT': str(root), 'TEST_CASE': case})
        actions_file = root / 'actions'
        actions = actions_file.read_text() if actions_file.exists() else ''
        success = case in successful_cases
        assert (result.returncode == 0) == success, (case, result.stdout, result.stderr)
        if success:
            assert 'systemctl restart nginx' in actions
            assert actions.index('nginx -t', actions.index('install nginx')) < actions.index('systemctl restart')
            assert 'systemctl is-active --quiet nginx' in actions
            if case == 'managed-brotli':
                assert actions.index('brotli-build') < actions.index('install nginx')
                assert 'infra-nginx-brotli.deb' in actions
            config = (root / 'etc/nginx/nginx.conf').read_text()
            assert 'www-data' in config and 'sites-enabled/*' in config
            assert enabled.is_symlink() and enabled.resolve() == default
            reject_config = default.read_text()
            for listen in ('80', '[::]:80', '443 ssl', '[::]:443 ssl'):
                assert f'listen {listen} default_server;' in reject_config
            assert 'ssl_reject_handshake on;' in reject_config
            assert reject_config.count('return 444;') == 2
            assert 'ssl_certificate' not in reject_config
            assert default.stat().st_mode & 0o777 == 0o644

            if existing:
                assert config == original
                assert (root / 'etc/nginx/sites-enabled/example.com').is_symlink()
                assert site.read_text() == 'site config'
                backups = list((root / 'root').glob('nginx-config.*'))
                assert (backups[0] / str(root).lstrip('/') / 'etc/nginx/nginx.conf').exists()
                if original_default is not None:
                    saved = backups[0] / str(root).lstrip('/') / 'etc/nginx/sites-available/default'
                    assert saved.read_bytes() == original_default

            if case == 'existing-default':
                # A repeated upgrade keeps the rejection policy and named sites.
                repeated = subprocess.run(['bash', '-c', script], text=True, capture_output=True,
                                          env={**os.environ, 'TEST_ROOT': str(root), 'TEST_CASE': case})
                assert repeated.returncode == 0, (repeated.stdout, repeated.stderr)
                assert default.read_text() == reject_config
                assert site.read_text() == 'site config'
        else:
            if case != 'invalid-after-install':
                assert 'install nginx' not in actions, (case, actions)
            assert 'systemctl' not in actions
        if case == 'bad-key':
            assert not (root / 'etc/apt/sources.list.d/nginx.list').exists()
        if case in protected_cases:
            assert 'refresh' not in actions
            assert site.read_text() == 'site config'
            if original_default is not None:
                assert default.read_bytes() == original_default
            if original_link is not None:
                assert os.readlink(enabled) == original_link
        print(f'NGINX {case}: passed')
PY

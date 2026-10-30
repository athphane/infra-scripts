#!/usr/bin/env bash
# Exercise MySQL upgrades in a temporary filesystem; never touch host services.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
source = (repo / 'scripts/install-mysql.sh').read_text()
mocks = r'''
require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() {
    echo "install $*" >> "$TEST_ROOT/actions"
    if [[ $1 == mysql-server ]]; then
        touch "$TEST_ROOT/upgraded"
        printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/usr/sbin/mysqld"
        chmod +x "$TEST_ROOT/usr/sbin/mysqld"
    fi
}
dpkg() {
    if [[ $1 == --print-architecture ]]; then
        echo amd64
    else
        [[ $(printf '%s\n' "$2" "$4" | sort -V | head -n 1) == "$4" ]]
    fi
}
mysql() {
    if [[ $* == *'SELECT VERSION()'* ]]; then
        if [[ -e $TEST_ROOT/upgraded ]]; then
            echo 8.4.13
        elif [[ $TEST_CASE == unsupported ]]; then
            echo 5.7.44
        elif [[ $TEST_CASE == old-version ]]; then
            echo 8.0.34
        else
            echo 8.0.46
        fi
    elif [[ $* == *mysql_native_password* ]]; then
        if [[ $TEST_CASE == legacy ]]; then echo 1; else echo 0; fi
    elif [[ $* == *bind_address* ]]; then
        printf '127.0.0.1\t127.0.0.1\n'
    fi
}
mysqldump() {
    echo dump >> "$TEST_ROOT/actions"
    [[ $TEST_CASE != failed-backup ]] || return 1
    echo 'database backup'
}
apt-cache() {
    version=8.4.13-1ubuntu24.04
    origin=https://repo.mysql.com/apt/ubuntu/
    component=mysql-8.4-lts
    [[ $TEST_CASE != wrong-version ]] || version=9.7.1-1ubuntu24.04
    [[ $TEST_CASE != wrong-origin ]] || origin=https://example.com/ubuntu/
    [[ $TEST_CASE != wrong-component ]] || component=mysql-innovation
    if [[ $1 == policy ]]; then
        echo "Candidate: $version"
    else
        echo "$2 | $version | $origin noble/$component amd64 Packages"
    fi
}
curl() { echo key > "${@: -1}"; }
gpg() {
    if [[ $* == *--show-keys* ]]; then
        echo 'pub:-:4096:1:KEY:'
        if [[ $TEST_CASE == bad-key ]]; then
            echo 'fpr:::::::::UNTRUSTED:'
        else
            echo 'fpr:::::::::BCA43417C3B485DD128EC6D4B7B3B788A8D3785C:'
        fi
    else
        cp "${@: -1}" "$4"
    fi
}
systemctl() { echo "systemctl $*" >> "$TEST_ROOT/actions"; }
'''

cases = ('fresh', 'upgrade', 'unsupported', 'old-version', 'legacy',
         'failed-backup', 'bad-key', 'wrong-origin', 'wrong-version', 'wrong-component')
for case in cases:
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        for name in ('etc/apt/sources.list.d', 'etc/apt/preferences.d',
                     'usr/share/keyrings', 'root', 'run/systemd/system', 'usr/sbin'):
            (root / name).mkdir(parents=True)
        (root / 'etc/os-release').write_text('ID=ubuntu\nVERSION_CODENAME=noble\n')
        if case != 'fresh':
            server = root / 'usr/sbin/mysqld'
            server.write_text('#!/usr/bin/env bash\nexit 0\n')
            server.chmod(0o755)
            (root / 'etc/mysql/mysql.conf.d').mkdir(parents=True)
            (root / 'etc/mysql/mysql.conf.d/existing.cnf').write_text('existing config')

        script = source
        for prefix in ('/etc/', '/usr/sbin/', '/usr/share/', '/root/', '/run/', '/var/'):
            script = script.replace(prefix, str(root) + prefix)
        for name in ('common.sh', 'lib/packages.sh', 'lib/mysql.sh'):
            script = script.replace(f'"$(dirname "$0")/{name}"', f'"{repo}/scripts/{name}"')
        script = script.replace('[[ $# == 0 ]]', mocks + '\n[[ $# == 0 ]]', 1)
        result = subprocess.run(['bash', '-c', script], text=True, capture_output=True,
                                env={**os.environ, 'TEST_ROOT': str(root), 'TEST_CASE': case})
        actions_file = root / 'actions'
        actions = actions_file.read_text() if actions_file.exists() else ''
        success = case in ('fresh', 'upgrade')
        assert (result.returncode == 0) == success, (case, result.stdout, result.stderr)
        if success:
            assert 'systemctl restart mysql' in actions
            repository = (root / 'etc/apt/sources.list.d/infra-mysql.list').read_text()
            assert 'noble mysql-8.4-lts' in repository and 'signed-by=' in repository
            if case == 'upgrade':
                assert actions.index('dump') < actions.index('install mysql-server')
                backup = next((root / 'root').glob('mysql-backup.*'))
                dump = backup / 'all-databases.sql'
                assert dump.read_text() == 'database backup\n'
                assert dump.stat().st_mode & 0o777 == 0o600
                saved_config = backup / str(root).lstrip('/') / 'etc/mysql/mysql.conf.d/existing.cnf'
                assert saved_config.read_text() == 'existing config'
        else:
            assert 'install mysql-server' not in actions, (case, actions)
            assert 'systemctl' not in actions
        if case == 'bad-key':
            assert not (root / 'etc/apt/sources.list.d/infra-mysql.list').exists()
        print(f'MySQL {case}: passed')
PY

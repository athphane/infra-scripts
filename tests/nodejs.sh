#!/usr/bin/env bash
# Exercise Node.js release resolution and upgrades without host package changes.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
source = (repo / 'scripts/install-nodejs.sh').read_text()
mocks = r'''
require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() { echo "bootstrap $*" >> "$TEST_ROOT/actions"; }
dpkg() {
    if [[ $TEST_CASE == unsupported ]]; then echo armhf; else echo arm64; fi
}
curl() {
    echo "download ${@: -3:1}" >> "$TEST_ROOT/actions"
    [[ $TEST_CASE != download-failed ]] || return 22
    if [[ ${@: -3:1} == https://nodejs.org/dist/index.json ]]; then
        cp "$TEST_ROOT/releases.json" "${@: -1}"
    else
        echo key > "${@: -1}"
    fi
}
gpg() {
    [[ $TEST_CASE != bad-key ]] || return 2
    cp "${@: -1}" "$4"
}
apt-cache() {
    version=$TEST_VERSION-1nodesource1
    origin=https://deb.nodesource.com/node_${TEST_VERSION%%.*}.x
    case $TEST_CASE in
        stale) version=18.19.1+dfsg-6ubuntu5 ;;
        lag) version=26.12.1-1nodesource1 ;;
        missing) version='(none)' ;;
        wrong-origin) origin=https://example.com/node_26.x ;;
        wrong-major-origin) origin=https://deb.nodesource.com/node_24.x ;;
    esac
    if [[ $1 == policy ]]; then
        echo "Candidate: $version"
    else
        echo " nodejs | $version | $origin nodistro/main arm64 Packages"
    fi
}
apt-get() {
    echo "apt $*" >> "$TEST_ROOT/actions"
    [[ $DEBIAN_FRONTEND == noninteractive ]]
    [[ $* == *"nodejs=$TEST_VERSION-1nodesource1 libnode-dev-" ]]
    [[ $TEST_CASE != install-failed ]] || return 100
    version=$TEST_VERSION
    [[ $TEST_CASE != wrong-installed ]] || version=18.19.1
    printf '#!/usr/bin/env bash\necho v%s\n' "$version" > "$TEST_ROOT/usr/bin/node"
    printf '#!/usr/bin/env bash\n[[ $PATH == /usr/bin:/bin ]]\necho 11.20.0\n' > "$TEST_ROOT/usr/bin/npm"
    chmod +x "$TEST_ROOT/usr/bin/node" "$TEST_ROOT/usr/bin/npm"
}
'''

cases = (
    'fresh', 'upgrade', 'rerun', 'future', 'stale', 'lag', 'missing',
    'wrong-origin', 'wrong-major-origin', 'download-failed', 'bad-json',
    'no-stable', 'obsolete', 'bad-key', 'install-failed', 'wrong-installed',
    'unsupported', 'duplicate-source',
)
for case in cases:
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        for directory in ('etc/apt/sources.list.d', 'etc/apt/preferences.d',
                          'etc/apt/keyrings', 'usr/bin'):
            (root / directory).mkdir(parents=True)

        version = '28.0.0' if case == 'future' else '26.13.0'
        releases = [{'version': value} for value in (
            'v27.0.0-alpha.0', 'v24.22.2', 'v26.9.0', 'v26.13.0', 'v26.12.1',
        )]
        if case == 'future':
            releases.append({'version': 'v28.0.0'})
        elif case == 'no-stable':
            releases = [{'version': 'v27.0.0-rc.1'}]
        elif case == 'obsolete':
            releases = [{'version': 'v18.19.1'}]
        release_file = root / 'releases.json'
        release_file.write_text('invalid json' if case == 'bad-json' else json.dumps(releases))

        if case in ('upgrade', 'rerun'):
            for binary, old_version in (('node', 'v18.19.1'), ('npm', '9.2.0')):
                path = root / 'usr/bin' / binary
                path.write_text(f'#!/usr/bin/env bash\necho {old_version}\n')
                path.chmod(0o755)
        if case == 'rerun':
            (root / 'etc/apt/sources.list.d/infra-nodejs.sources').write_text(
                'Types: deb\nURIs: https://deb.nodesource.com/node_24.x\n'
            )
        if case == 'duplicate-source':
            (root / 'etc/apt/sources.list.d/nodesource.list').write_text(
                'deb https://deb.nodesource.com/node_18.x nodistro main\n'
            )

        script = source
        for prefix in ('/etc/', '/usr/bin/'):
            script = script.replace(prefix, str(root) + prefix)
        # Keep npm's verification PATH pointing at the standard system binaries.
        script = script.replace(f'PATH={root}/usr/bin:/bin', 'PATH=/usr/bin:/bin')
        for name in ('common.sh', 'lib/packages.sh'):
            script = script.replace(f'"$(dirname "$0")/{name}"', f'"{repo}/scripts/{name}"')
        script = script.replace('[[ $# == 0 ]]', mocks + '\n[[ $# == 0 ]]', 1)
        result = subprocess.run(
            ['bash', '-c', script], text=True, capture_output=True,
            env={**os.environ, 'TEST_ROOT': str(root), 'TEST_CASE': case, 'TEST_VERSION': version},
        )
        actions_file = root / 'actions'
        actions = actions_file.read_text() if actions_file.exists() else ''
        success = case in ('fresh', 'upgrade', 'rerun', 'future')
        assert (result.returncode == 0) == success, (case, result.stdout, result.stderr)
        if success:
            assert f'nodejs={version}-1nodesource1 libnode-dev-' in actions, actions
            assert 'bootstrap ca-certificates curl gnupg jq' in actions
            repository = (root / 'etc/apt/sources.list.d/infra-nodejs.sources').read_text()
            assert f'https://deb.nodesource.com/node_{version.split(".")[0]}.x' in repository
            assert 'Architectures: arm64' in repository and 'Signed-By:' in repository
            assert f'v{version}' in result.stdout and '11.20.0' in result.stdout
        elif case not in ('install-failed', 'wrong-installed'):
            assert 'apt ' not in actions, (case, actions)
        if case in ('unsupported', 'duplicate-source'):
            assert not actions, (case, actions)
        print(f'Node.js {case}: passed')
PY

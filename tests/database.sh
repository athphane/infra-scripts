#!/usr/bin/env bash
# Check name validation and exact database grants without contacting MySQL.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
source = (repo / 'scripts/database.sh').read_text()
mocks = r'''
require_root() { :; }
run_start() { :; }
mysql() {
    if [[ $* == *partial_revokes* ]]; then
        echo "$TEST_PARTIAL_REVOKES"
        return
    fi
    sql=$(cat)
    if [[ $sql == *information_schema* ]]; then
        printf '%s\n' "$sql" > "$TEST_ROOT/preflight.sql"
        echo "${TEST_EXISTING_OBJECTS:-0}"
    else
        printf '%s\n' "$sql" > "$TEST_ROOT/statements.sql"
    fi
}
openssl() { echo 0123456789abcdef; }
'''

cases = [('app', '0', True), ('test_database', '0', True),
         ('test_database', '1', True), ('app__123_', '0', True),
         ('test_database', 'unknown', False), ('a' * 27, '0', True),
         ('existing_user', '0', False)]
for invalid in ('_app', 'App', 'test-db', 'test%db', "test'db",
                'a' * 28, 'a' * 31, 'a' * 32, ''):
    cases.append((invalid, '0', False))

for name, partial_revokes, success in cases:
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        script = source.replace('"$(dirname "$0")/common.sh"',
                                f'"{repo}/scripts/common.sh"')
        script = script.replace('/root/database-', str(root) + '/database-')
        script = script.replace('[[ $# == 1 ]]', mocks + '\n[[ $# == 1 ]]', 1)
        result = subprocess.run(['bash', '-c', script, 'database.sh', name],
                                text=True, capture_output=True,
                                env={**os.environ, 'TEST_ROOT': str(root),
                                     'TEST_PARTIAL_REVOKES': partial_revokes,
                                     'TEST_EXISTING_OBJECTS': '1' if name == 'existing_user' else '0'})
        assert (result.returncode == 0) == success, (name, result.stdout, result.stderr)
        statements = root / 'statements.sql'
        if success:
            user = f'{name}_user'
            preflight = (root / 'preflight.sql').read_text()
            assert f"WHERE User='{user}'" in preflight
            sql = statements.read_text()
            assert f'CREATE DATABASE `{name}` CHARACTER SET utf8mb4;' in sql
            grant_name = name.replace('_', r'\_') if partial_revokes == '0' else name
            for host in ('localhost', '127.0.0.1'):
                assert f"CREATE USER '{user}'@'{host}' IDENTIFIED BY" in sql
                assert f"GRANT ALL PRIVILEGES ON `{grant_name}`.* TO '{user}'@'{host}';" in sql
            credential = root / f'database-{name}.txt'
            assert f'DB_DATABASE={name}\n' in credential.read_text()
            assert f'DB_USERNAME={user}\n' in credential.read_text()
            assert credential.stat().st_mode & 0o777 == 0o600
        else:
            assert not statements.exists()
            assert not list(root.glob('database-*.txt'))
print('Database name validation and exact grants passed (both partial_revokes modes).')
PY

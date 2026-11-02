#!/usr/bin/env bash
# Exercise real bundle creation/extraction with mocked server administration.
# No network, service changes, database access or real user creation.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import gzip
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

repo = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location('migration', repo / 'scripts/lib/migration.py')
migration = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(migration)

with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    scripts = root / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)
    source = root / 'old-site'
    source.mkdir()
    for name in ('vendor/autoload.php', 'public/index.php', 'artisan', 'composer.json',
                 'public/build/manifest.json', 'storage/app/public/upload.txt',
                 'storage/logs/laravel.log', 'bootstrap/cache/config.php',
                 'storage/framework/down', 'tmp/private', 'logs/private', 'public/hot'):
        path = source / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('fixture')
    (source / 'public/storage').symlink_to(source / 'storage/app/public')
    (source / 'compose.yaml').write_text('services: {}\n')
    original_env = ('# Keep original settings and quoting\nAPP_KEY="base64:original-secret"\n'
                    'APP_URL=https://example.com\nDB_CONNECTION=mysql\nDB_HOST=127.0.0.1\n'
                    'DB_PORT=3306\nDB_DATABASE=old_app\nDB_USERNAME=old_login\n'
                    'DB_PASSWORD="old-password"\nMAIL_PASSWORD="shared-mail-secret"\n'
                    'APP_MAINTENANCE_DRIVER=file\n')
    (source / '.env').write_text(original_env)
    original_files = {str(path.relative_to(source)): path.read_bytes()
                      for path in source.rglob('*') if path.is_file()}

    mocks = root / 'bin'
    mocks.mkdir()
    home = root / 'home'
    home.mkdir()
    state = root / 'state'
    credentials = root / 'root'
    credentials.mkdir()
    events = root / 'events.jsonl'
    web = root / 'srv/www'
    nginx = root / 'etc/nginx'
    nginx.mkdir(parents=True)

    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')
    entry = scripts / 'migrate-laravel.sh'
    text = entry.read_text().replace('[[ -t 0 ]]', 'true')
    text = text.replace('--chown=root:root', '')
    text = text.replace('/srv/www/', str(web) + '/')
    text = text.replace('/etc/nginx/', str(nginx) + '/')
    text = text.replace('/root/database-', str(credentials) + '/database-')
    text = text.replace('PATH=/usr/local/bin:/usr/bin:/bin', f'PATH={mocks}:/usr/bin:/bin')
    entry.write_text(text)

    common_mock = f'''import gzip, json, os, pathlib, sys
root = pathlib.Path({str(root)!r})
args = sys.argv[1:]
with (root / 'events.jsonl').open('a') as stream:
    stream.write(json.dumps([pathlib.Path(sys.argv[0]).name, *args]) + '\\n')
'''

    def executable(path, body):
        path.write_text('#!/usr/bin/env python3\n' + common_mock + body)
        path.chmod(0o755)

    executable(mocks / 'mysql', '''
query = ' '.join(args) if '-NBe' in args else sys.stdin.read()
if '@@port' in query: print('3306')
elif 'VERSION()' in query: print('8.4.13')
else: print('1' if (root / 'existing-db').exists() else '0')
''')
    for name in ('mysqldump', 'mysqlcheck', 'nginx', 'chown', 'composer', 'php-fpm8.4'):
        executable(mocks / name, '')
    executable(mocks / 'php', "print('8.4')\n")
    executable(mocks / 'getent', f"print('app:x:1001:1001::{home}:/bin/bash')\n")
    executable(mocks / 'id', 'sys.exit(1)\n')
    executable(mocks / 'runuser', '''
if 'tar' in args:
    owners = json.loads((root / 'directory-owners.json').read_text())
    destination = pathlib.Path(args[args.index('-C') + 1])
    for path, owner in owners.items():
        if pathlib.Path(path).is_dir() and pathlib.Path(path).is_relative_to(destination):
            assert owner == args[1], f'Extraction directory is owned by {owner}: {path}'
os.execvp(args[3], args[3:])
''')
    executable(mocks / 'install', '''
if '-d' in args:
    record = root / 'directory-owners.json'
    owners = json.loads(record.read_text()) if record.exists() else {}
    owner = args[args.index('-o') + 1] if '-o' in args else 'root'
    index = 0
    while index < len(args):
        if args[index] in ('-m', '-o', '-g'): index += 2
        elif args[index] == '-d': index += 1
        else:
            path = pathlib.Path(args[index])
            # GNU install -d creates implicit parents as root, even with -o.
            for parent in reversed((path, *path.parents)):
                if not parent.exists():
                    parent.mkdir()
                    owners[str(parent)] = 'root'
            owners[str(path)] = owner
            index += 1
    record.write_text(json.dumps(owners))
else:
    os.execv('/usr/bin/install', ['install', *args])
''')
    executable(mocks / 'php8.4', '''
if (root / 'fail-platform').exists() and 'check-platform-reqs' in args:
    sys.exit(19)
''')
    executable(mocks / 'curl', '''
if '-c' in args:
    pathlib.Path(args[args.index('-c') + 1]).write_text('cookie')
if '-w' in args:
    print('500' if (root / 'fail-http').exists() else ('200' if '-b' in args else '503'), end='')
''')

    # Reuse the production entry point and helpers; mock the already-tested
    # provisioning/SQL scripts at their external side-effect boundary.
    (scripts / 'site.sh').write_text(f'''#!/usr/bin/env bash
set -eu
echo 'site '"$*" >> '{root}/provision-events'
mkdir -p '{web}/'$1'/public' '{web}/'$1'/tmp/sessions' '{web}/'$1'/logs'
''')
    (scripts / 'database.sh').write_text(f'''#!/usr/bin/env bash
set -eu
echo database >> '{root}/provision-events'
cat > '{credentials}/database-'$1'.txt' <<ENV
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=$1
DB_USERNAME=${{1}}_user
DB_PASSWORD=new-secret-password
ENV
chmod 600 '{credentials}/database-'$1'.txt'
''')
    (scripts / 'mysql-backup.sh').write_text('''#!/usr/bin/env python3
import gzip, pathlib, sys
action, database, archive = sys.argv[1:]
if action == 'backup':
    with gzip.open(archive, 'wb') as stream: stream.write(b'CREATE TABLE example (id INT);\\n')
else:
    assert sys.stdin.readline().strip() == database
    assert gzip.decompress(pathlib.Path(archive).read_bytes()).startswith(b'CREATE TABLE')
''')
    # The production caller invokes this script with bash, as on the server.
    sql_mock = scripts / 'mysql-migration-fixture.py'
    sql_mock.write_text((scripts / 'mysql-backup.sh').read_text())
    (scripts / 'mysql-backup.sh').write_text(f'#!/usr/bin/env bash\nexec python3 "{sql_mock}" "$@"\n')

    environment = dict(os.environ, PATH=f'{mocks}:' + os.environ['PATH'], INFRA_STATE_DIR=str(state))

    def run(*args, expected=0, answer='old_app\n'):
        result = subprocess.run(['bash', str(entry), *map(str, args)], input=answer,
                                text=True, capture_output=True, env=environment)
        assert result.returncode == expected, (args, result)
        for secret in ('original-secret', 'old-password', 'shared-mail-secret', 'new-secret-password'):
            assert secret not in result.stdout + result.stderr
        return result

    bundle = root / 'bundle'
    run('export', source, source / 'bundle', '8.4', expected=1)
    run('export', source, bundle, '8.4')
    assert bundle.stat().st_mode & 0o777 == 0o700
    run('export', source, bundle, '8.4', expected=1)
    assert (source / '.env').read_text() == original_env
    assert all((source / path).read_bytes() == data for path, data in original_files.items())
    manifest = migration.verify(bundle)
    assert manifest['database'] == 'old_app'
    with tarfile.open(bundle / 'files.tar.gz') as archive:
        storage = archive.getmember('./public/storage')
        assert storage.issym() and storage.linkname == '../storage/app/public'
        assert not any('storage/framework/' in member.name for member in archive)

    # Corruption, unsupported env settings, and malicious tar paths must fail
    # before creating a user, vhost, database or destination environment.
    damaged = root / 'damaged'
    shutil.copytree(bundle, damaged)
    (damaged / 'source.env').write_text('damaged')
    run('import', 'example.com', 'app', damaged, expected=1)
    assert not (root / 'provision-events').exists()
    for key, value in (('DB_HOST', 'remote.example.com'), ('DB_CONNECTION', 'sqlite'),
                       ('APP_KEY', ''), ('DB_DATABASE', 'mysql'), ('DB_URL', 'mysql://remote')):
        invalid = root / 'invalid.env'
        lines = [line for line in original_env.splitlines() if not line.startswith(key + '=')]
        invalid.write_text('\n'.join([*lines, key + '=' + value]) + '\n')
        try:
            migration.source_metadata(invalid)
        except ValueError:
            pass
        else:
            raise AssertionError(f'Unsupported environment accepted: {key}')

    for extra in ('APP_KEY=duplicate-secret\n', 'CERTIFICATE="multiline\nvalue"\n'):
        invalid.write_text(original_env + extra)
        try:
            migration.source_metadata(invalid)
        except ValueError:
            pass
        else:
            raise AssertionError('Ambiguous environment accepted')

    bad_database = root / 'bad-database'
    shutil.copytree(bundle, bad_database)
    (bad_database / 'database.sql.gz').write_bytes(b'not gzip')
    record = json.loads((bad_database / 'manifest.json').read_text())
    record['sha256']['database.sql.gz'] = hashlib.sha256(b'not gzip').hexdigest()
    (bad_database / 'manifest.json').write_text(json.dumps(record))
    run('import', 'example.com', 'app', bad_database, expected=1)
    assert not (root / 'provision-events').exists()

    for index, attack in enumerate(('traversal', 'symlink-parent', 'symlink-chain', 'hardlink', 'runtime', 'privileged')):
        bad = root / f'bad-{index}'
        shutil.copytree(bundle, bad)
        with tarfile.open(bad / 'files.tar.gz', 'w:gz') as archive:
            with tarfile.open(bundle / 'files.tar.gz') as original:
                for member in original:
                    archive.addfile(member, original.extractfile(member) if member.isfile() else None)
            member = tarfile.TarInfo('../escaped' if attack == 'traversal' else 'malicious')
            if attack == 'symlink-parent':
                member.type = tarfile.SYMTYPE
                member.linkname = 'public'
                archive.addfile(member)
                member = tarfile.TarInfo('malicious/child')
            elif attack == 'symlink-chain':
                member.type = tarfile.SYMTYPE
                member.linkname = '.'
                archive.addfile(member)
                member = tarfile.TarInfo('escape')
                member.type = tarfile.SYMTYPE
                member.linkname = 'malicious/..'
            elif attack == 'hardlink':
                member.type = tarfile.LNKTYPE
                member.linkname = '../escaped'
            elif attack == 'runtime':
                member.name = 'storage/framework/down'
            elif attack == 'privileged':
                member.mode = 0o4755
            archive.addfile(member, io.BytesIO())
        record = json.loads((bad / 'manifest.json').read_text())
        record['sha256']['files.tar.gz'] = hashlib.sha256((bad / 'files.tar.gz').read_bytes()).hexdigest()
        (bad / 'manifest.json').write_text(json.dumps(record))
        run('import', 'example.com', 'app', bad, expected=1)
        assert not (root / 'provision-events').exists()

    (root / 'existing-db').touch()
    run('import', 'example.com', 'app', bundle, expected=1)
    assert not (root / 'provision-events').exists()
    (root / 'existing-db').unlink()
    run('import', 'different.com', 'app', bundle, expected=1)
    assert not (root / 'provision-events').exists()

    result = run('import', 'example.com', 'app', bundle, '--alias', 'admin.example.com')
    base = web / 'example.com'
    final_env = (base / '.env').read_text()
    assert 'APP_KEY="base64:original-secret"' in final_env
    assert 'MAIL_PASSWORD="shared-mail-secret"' in final_env
    assert 'DB_PASSWORD=new-secret-password' in final_env
    assert 'old-password' not in final_env and 'old_login' not in final_env
    assert (base / '.env').stat().st_mode & 0o777 == 0o600
    assert base.stat().st_mode & 0o777 == 0o750
    assert (base / 'storage/framework/down').exists()
    owners = json.loads((root / 'directory-owners.json').read_text())
    assert all(owner == 'app' for path, owner in owners.items()
               if Path(path).is_dir() and Path(path).is_relative_to(base))
    assert (base / 'public/storage').resolve() == base / 'storage/app/public'
    assert '--alias admin.example.com' in (root / 'provision-events').read_text()
    assert 'Container configuration needs separate migration/review' in result.stdout
    events_before = (root / 'provision-events').read_bytes()
    run('import', 'example.com', 'app', bundle, expected=1)
    assert (root / 'provision-events').read_bytes() == events_before
    calls = [json.loads(line) for line in events.read_text().splitlines()]
    assert any(row[0] == 'runuser' and 'tar' in row for row in calls)
    assert not any('key:generate' in row or 'migrate' in row or 'up' in row for row in calls)

    # A failure after provisioning retains the staged app and recovery bundle.
    shutil.rmtree(base)
    (credentials / 'database-old_app.txt').unlink()
    (root / 'fail-platform').touch()
    run('import', 'example.com', 'app', bundle, expected=19)
    assert (base / 'storage/framework/down').exists()
    history = json.loads((state / 'runs/migrate-laravel-example.com.json').read_text())
    assert history['result'] == 'failed'
    assert list((state / 'migrations').glob('example.com.*/database-before.sql.gz'))

    shutil.rmtree(base)
    (credentials / 'database-old_app.txt').unlink()
    (root / 'fail-platform').unlink()
    (root / 'fail-http').touch()
    run('import', 'example.com', 'app', bundle, expected=1)
    assert (base / 'storage/framework/down').exists()

    # Failed exports never publish an incomplete bundle or leave a secret
    # temporary directory behind. An outside symlink is not portable.
    (source / 'outside').symlink_to('/etc/passwd')
    failed_export = root / 'failed-export'
    run('export', source, failed_export, '8.4', expected=1)
    assert not failed_export.exists()
    assert not list(root.glob('.migration.*'))

print('Laravel migration export/import, secrets, archive validation, collision and failure checks passed.')
PY

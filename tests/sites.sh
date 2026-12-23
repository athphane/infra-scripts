#!/usr/bin/env bash
# Exercise site aliases and certificate arguments without changing the host.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])


class Server:
    def __init__(self, root):
        self.root = root
        self.scripts = root / 'scripts'
        shutil.copytree(repo / 'scripts', self.scripts)
        self.bin = root / 'bin'
        self.bin.mkdir()
        self.available = root / 'etc/nginx/sites-available'
        self.enabled = root / 'etc/nginx/sites-enabled'
        for directory in (self.available, self.enabled, root / 'etc/nginx/conf.d',
                          root / 'etc/nginx/snippets',
                          root / 'etc/php/8.4/fpm/pool.d'):
            directory.mkdir(parents=True)

        for name in ('site.sh', 'set-upload-limit.sh', 'https.sh', 'lib/nginx-sites.sh'):
            path = self.scripts / name
            text = path.read_text()
            for prefix in ('/etc/', '/srv/', '/home/'):
                text = text.replace(prefix, str(root) + prefix)
            path.write_text(text)

        with (self.scripts / 'common.sh').open('a') as stream:
            stream.write('\nrequire_root() { :; }\n')

        mock = '''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys
root = Path(os.environ['TEST_ROOT'])
command = Path(sys.argv[0]).name
args = sys.argv[1:]
with (root / 'actions').open('a') as stream:
    stream.write(json.dumps([command, *args]) + '\\n')
if command == 'id':
    sys.exit(1)
if command == 'useradd':
    (root / 'home' / args[-1]).mkdir(parents=True)
if command == 'install':
    index = 0
    while index < len(args):
        if args[index] in ('-m', '-o', '-g'):
            index += 2
        elif args[index] == '-d':
            index += 1
        else:
            Path(args[index]).mkdir(parents=True, exist_ok=True)
            index += 1
if command.startswith('php-fpm') and args == ['-i']:
    if os.environ.get('NO_FPM_INFO'):
        sys.exit(1)
    print('upload_max_filesize => 8M => 8M')
    sys.exit(0)
if command == 'php':
    print('8.4')
if command in ('nginx', 'systemctl', 'php-fpm8.4'):
    counter = root / (command + '-calls')
    number = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(number))
    if os.environ.get('FAIL_' + command.upper()) == str(number):
        sys.exit(1)
if command == 'certbot' and os.environ.get('FAIL_CERTBOT'):
    sys.exit(23)
'''
        for command in ('nginx', 'systemctl', 'certbot', 'id', 'useradd',
                        'usermod', 'install', 'php', 'php-fpm8.4'):
            path = self.bin / command
            path.write_text(mock)
            path.chmod(0o755)

        self.environment = dict(os.environ, PATH=f'{self.bin}:' + os.environ['PATH'],
                                TEST_ROOT=str(root), INFRA_STATE_DIR=str(root / 'state'))

    def run(self, name, *args, expected=0, **environment):
        result = subprocess.run(['bash', str(self.scripts / name), *args],
                                text=True, capture_output=True,
                                env={**self.environment, **environment})
        assert result.returncode == expected, (args, result)
        return result

    def site(self, domain, names=None, listen='80', extra=''):
        config = self.available / domain
        config.write_text(f'server {{\n    listen {listen};\n'
                          f'    server_name {names or domain};\n{extra}}}\n')
        (self.enabled / domain).symlink_to(config)
        return config

    def actions(self, command):
        path = self.root / 'actions'
        rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [row[1:] for row in rows if row[0] == command]


with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)

    def server(name):
        path = root / name
        path.mkdir()
        return Server(path)

    # Existing syntax still works, as do aliases for every site type/exposure.
    for kind in ('php', 'static', 'proxy'):
        for exposure in ('direct', 'tunnel'):
            fixture = server(f'{kind}-{exposure}')
            fifth = 'http://127.0.0.1:3000' if kind == 'proxy' else '8.4'
            fixture.run('site.sh', 'example.com', 'app', kind, exposure, fifth,
                        '--alias', 'admin.example.com', '--alias', 'example.com',
                        '--alias', 'admin.example.com')
            config = (fixture.available / 'example.com').read_text()
            assert 'server_name example.com admin.example.com;' in config
            assert config.count('admin.example.com') == 1
            assert ('listen 80;' if exposure == 'direct' else 'listen 127.0.0.1:8080;') in config
            assert not (fixture.available / 'admin.example.com').exists()
            assert len(fixture.actions('useradd')) == (0 if kind == 'proxy' else 1)
            if kind == 'php':
                pool = fixture.root / 'etc/php/8.4/fpm/pool.d/infra-app.conf'
                settings = pool.read_text()
                assert 'listen = /run/php/infra-app.sock' in settings
                assert 'php_admin_value[upload_max_filesize] = 32M' in settings
                assert 'php_admin_value[post_max_size] = 33M' in settings
                assert 'client_max_body_size 33m;' in config
            else:
                assert 'client_max_body_size 32m;' in config

            if exposure == 'direct':
                fixture.run('https.sh', 'example.com', 'you@example.com')
                args = fixture.actions('certbot')[0]
                assert [args[i + 1] for i, value in enumerate(args) if value == '-d'] == [
                    'example.com', 'admin.example.com']
            else:
                fixture.run('https.sh', 'example.com', 'you@example.com', expected=1)
                assert not fixture.actions('certbot')

    fixture = server('uploads')
    fixture.run('site.sh', 'example.com', 'app', 'php', 'tunnel', '8.4')
    update = ('set-upload-limit.sh', 'example.com')
    pool = fixture.root / 'etc/php/8.4/fpm/pool.d/infra-app.conf'
    config = fixture.available / 'example.com'
    original = pool.read_text(), config.read_text()
    before = fixture.actions('systemctl')
    fixture.run(*update)
    assert fixture.actions('systemctl') == before

    # Recreate the old defaults, then verify both backups and the live files.
    old_pool = ''.join(line for line in original[0].splitlines(True)
                       if 'upload_max_filesize' not in line and 'post_max_size' not in line)
    old_config = original[1].replace('33m;', '32m;')
    pool.write_text(old_pool)
    config.write_text(old_config)
    result = fixture.run(*update)
    backup = next((fixture.root / 'state').glob('upload-example.com.*'))
    assert str(backup) in result.stdout
    assert (backup / 'pool.conf').read_text() == old_pool
    assert (backup / 'nginx.conf').read_text() == old_config
    assert config.read_text() == original[1]
    assert 'php_admin_value[upload_max_filesize] = 32M' in pool.read_text()
    assert 'php_admin_value[post_max_size] = 33M' in pool.read_text()
    assert fixture.actions('systemctl')[-2:] == [['reload', 'php8.4-fpm'], ['reload', 'nginx']]

    fixture.run(*update, '64')
    assert pool.read_text().count('upload_max_filesize') == 1
    assert 'php_admin_value[upload_max_filesize] = 64M' in pool.read_text()
    assert 'php_admin_value[post_max_size] = 65M' in pool.read_text()
    assert 'client_max_body_size 65m;' in config.read_text()
    saved = pool.read_bytes(), config.read_bytes()
    for command, offset in [('nginx', 2), ('php-fpm8.4', 2), ('systemctl', 1), ('systemctl', 2)]:
        calls = len(fixture.actions(command))
        failure = {'FAIL_' + command.upper(): str(calls + offset)}
        fixture.run(*update, expected=1, **failure)
        assert (pool.read_bytes(), config.read_bytes()) == saved
        if command == 'systemctl':
            assert len(fixture.actions(command)) == calls + offset + 2

    fixture.run(*update, '0', expected=1)
    duplicate = fixture.root / 'etc/php/8.3/fpm/pool.d/infra-app.conf'
    duplicate.parent.mkdir(parents=True)
    shutil.copyfile(pool, duplicate)
    fixture.run(*update, expected=1)
    assert (pool.read_bytes(), config.read_bytes()) == saved
    fixture.site('static.example.com')
    fixture.run('set-upload-limit.sh', 'static.example.com', expected=1)

    fixture = server('bulk')
    bulk = ('set-upload-limit.sh', '--all')
    static = fixture.site('static.example.com')
    unmanaged = fixture.site('other.example.com', extra='    fastcgi_pass unix:/run/php/custom.sock;\n')
    fixture.run(*bulk)
    assert not fixture.actions('systemctl')

    (fixture.root / 'etc/php/8.3/fpm/pool.d').mkdir(parents=True)
    shutil.copyfile(fixture.bin / 'php-fpm8.4', fixture.bin / 'php-fpm8.3')
    (fixture.bin / 'php-fpm8.3').chmod(0o755)
    managed = []
    for owner, version in [('alpha', '8.4'), ('beta', '8.4'), ('gamma', '8.3')]:
        domain = f'{owner}.example.com'
        fixture.run('site.sh', domain, owner, 'php', 'direct', version)
        managed.append((fixture.available / domain,
                        fixture.root / f'etc/php/{version}/fpm/pool.d/infra-{owner}.conf'))

    fixture.run('site.sh', 'disabled.example.com', 'disabled', 'php')
    (fixture.enabled / 'disabled.example.com').unlink()
    excluded = [static, unmanaged, fixture.available / 'disabled.example.com',
                fixture.root / 'etc/php/8.4/fpm/pool.d/infra-disabled.conf']
    untouched = [path.read_bytes() for path in excluded]
    # Preview a mixed batch without changing files, history or services.
    first_config, first_pool = managed[0]
    first_config.write_text(first_config.read_text().replace('33m;', '65m;'))
    first_pool.write_text(first_pool.read_text().replace('32M', '64M').replace('33M', '65M'))
    preview_files = {path: path.read_bytes() for pair in managed for path in pair}
    state = fixture.root / 'state'
    history = {path: path.read_bytes() for path in state.rglob('*') if path.is_file()}
    actions = (fixture.root / 'actions').read_bytes()
    preview = fixture.run(*bulk, '64', '--dry-run').stdout
    assert 'alpha.example.com already allows 64 MiB' in preview
    assert 'Would update beta.example.com (PHP 8.4) — 32 MiB → 64 MiB' in preview
    assert 'Would update gamma.example.com (PHP 8.3)' in preview
    assert 'Would update 2 of 3' in preview
    assert all(path.name not in preview for path in excluded)
    single = fixture.run('set-upload-limit.sh', '--dry-run', 'alpha.example.com').stdout
    assert 'Would update alpha.example.com (PHP 8.4) — 64 MiB → 32 MiB' in single
    assert 'Would update 1 of 1' in single
    assert all(path.read_bytes() == content for path, content in preview_files.items())
    assert history == {path: path.read_bytes() for path in state.rglob('*') if path.is_file()}
    assert (fixture.root / 'actions').read_bytes() == actions

    # Older sites can inherit a version-specific FPM limit.
    for _, pool in managed[:2]:
        pool.write_text(''.join(line for line in pool.read_text().splitlines(True)
                                if 'upload_max_filesize' not in line))
    preview = fixture.run(*bulk, '64', '--dry-run').stdout
    assert preview.count('8 MiB (inherited) → 64 MiB') == 2
    assert fixture.actions('php-fpm8.4').count(['-i']) == 1
    missing = fixture.run(*bulk, '--dry-run', NO_FPM_INFO='1').stdout
    assert missing.count('unknown (inherited) → 32 MiB') == 2
    for _, pool in managed[:2]:
        pool.write_bytes(preview_files[pool])

    before = len(fixture.actions('systemctl'))
    fixture.run(*bulk, '64')
    reloads = fixture.actions('systemctl')[before:]
    assert sorted(reloads[:-1]) == [['reload', 'php8.3-fpm'], ['reload', 'php8.4-fpm']]
    assert reloads[-1] == ['reload', 'nginx']
    assert [path.read_bytes() for path in excluded] == untouched
    for config, pool in managed:
        assert 'client_max_body_size 65m;' in config.read_text()
        assert 'php_admin_value[upload_max_filesize] = 64M' in pool.read_text()

    saved = {path: path.read_bytes() for pair in managed for path in pair}
    fixture.run(*bulk, '64')
    assert len(fixture.actions('systemctl')) == before + 3
    fixture.run(*bulk, expected=1, FAIL_SYSTEMCTL=str(before + 6))
    assert all(path.read_bytes() == content for path, content in saved.items())

    config.write_text(config.read_text().replace('client_max_body_size 65m;', ''))
    fixture.run(*bulk, '--dry-run', expected=1)
    fixture.run(*bulk, expected=1)
    assert all(path.read_bytes() == content for path, content in saved.items() if path != config)
    config.write_bytes(saved[config])
    fixture.run(*bulk)
    assert all('client_max_body_size 33m;' in site.read_text() for site, _ in managed)

    fixture = server('legacy')
    fixture.run('site.sh', 'example.com', 'app', 'php')
    assert 'server_name example.com;' in (fixture.available / 'example.com').read_text()
    fixture.run('https.sh', 'example.com', 'you@example.com')
    args = fixture.actions('certbot')[0]
    assert args.count('-d') == 1 and args[args.index('-d') + 1] == 'example.com'
    assert '--expand' in args and args[args.index('--cert-name') + 1] == 'example.com'
    assert fixture.actions('systemctl')[-1] == ['enable', '--now', 'certbot.timer']

    for kind in ('php', 'static', 'proxy'):
        fixture = server('performance-' + kind)
        (fixture.root / 'etc/nginx/snippets/infra-static-assets.conf').touch()
        arguments = ['example.com', 'app', kind, 'direct']
        if kind == 'proxy':
            arguments.append('http://127.0.0.1:3000')
        fixture.run('site.sh', *arguments)
        config = (fixture.available / 'example.com').read_text()
        include = f'include {fixture.root}/etc/nginx/snippets/infra-static-assets.conf;'
        assert (include in config) == (kind != 'proxy')

    # Alias-only mode preserves application settings and existing aliases;
    # rerunning it is a no-op and does not provision users/pools/directories.
    fixture = server('existing')
    config = fixture.site('example.com', 'example.com www.example.com',
                          extra='    root /srv/www/example.com/public;\n')
    original = config.read_bytes()
    fixture.run('site.sh', 'example.com', '--alias', 'admin.example.com')
    assert 'server_name example.com www.example.com admin.example.com;' in config.read_text()
    assert 'root /srv/www/example.com/public;' in config.read_text()
    backups = list(fixture.available.glob('example.com.backup.*'))
    assert len(backups) == 1 and backups[0].read_bytes() == original
    before = config.read_bytes()
    reloads = fixture.actions('systemctl')
    fixture.run('site.sh', 'example.com', '--alias', 'admin.example.com')
    assert config.read_bytes() == before
    assert fixture.actions('systemctl') == reloads
    assert not fixture.actions('useradd') and not fixture.actions('install')
    fixture.run('https.sh', 'example.com', 'you@example.com', 'admin.example.com')
    args = fixture.actions('certbot')[0]
    assert {args[i + 1] for i, value in enumerate(args) if value == '-d'} == {
        'example.com', 'www.example.com', 'admin.example.com'}
    assert args.count('-d') == 3

    # Certbot may split HTTP and HTTPS into two blocks in the primary file.
    fixture = server('existing-tls')
    config = fixture.site('example.com', extra='    return 301 https://$host$request_uri;\n')
    with config.open('a') as stream:
        stream.write('server {\n    listen 443 ssl;\n'
                     '    server_name example.com; # managed by Certbot\n'
                     '    ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;\n}\n')
    fixture.run('site.sh', 'example.com', '--alias', 'admin.example.com')
    assert config.read_text().count('server_name example.com admin.example.com;') == 2
    assert '# managed by Certbot' in config.read_text()
    assert 'ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;' in config.read_text()
    fixture.run('https.sh', 'example.com', 'you@example.com')

    # A certificate can also cover explicitly requested, separate direct sites.
    fixture = server('separate-sites')
    fixture.site('example.com')
    fixture.site('admin.example.com', listen='[::]:80')
    fixture.run('https.sh', 'example.com', 'you@example.com', 'admin.example.com')
    assert fixture.actions('certbot')[0].count('-d') == 2

    # Read multiline declarations for certificate coverage, including comments.
    fixture = server('multiline')
    fixture.site('example.com', 'example.com # primary\n        admin.example.com')
    fixture.run('https.sh', 'example.com', 'you@example.com')
    assert fixture.actions('certbot')[0].count('-d') == 2
    fixture.run('site.sh', 'example.com', '--alias', 'other.example.com', expected=1)
    assert not list(fixture.available.glob('*.backup.*'))

    # Validation and collisions fail before changing a site or invoking Certbot.
    fixture = server('invalid')
    config = fixture.site('example.com')
    fixture.site('elsewhere.com', 'elsewhere.com admin.example.com')
    original = config.read_bytes()
    for alias in ('admin.example.com', '*.example.com', 'bad;name.com', '../example.com'):
        fixture.run('site.sh', 'example.com', '--alias', alias, expected=1)
        assert config.read_bytes() == original
    fixture.run('site.sh', 'new.example.com', 'app', 'static',
                '--alias', 'admin.example.com', expected=1)
    fixture.run('site.sh', 'example.com', '--alias', expected=1)
    fixture.run('https.sh', 'example.com', 'you@example.com', 'missing.example.com', expected=1)
    fixture.run('https.sh', 'example.com', 'you@example.com', '*.example.com', expected=1)
    fixture.run('https.sh', 'example.com', expected=1)
    assert not fixture.actions('certbot') and not fixture.actions('systemctl')
    assert not fixture.actions('useradd')
    assert not (fixture.available / 'new.example.com').exists()

    fixture = server('conf-d-conflict')
    conflict = fixture.root / 'etc/nginx/conf.d/other.conf'
    conflict.write_text('server {\n    server_name admin.example.com;\n}\n')
    fixture.run('site.sh', 'example.com', 'app', 'static',
                '--alias', 'admin.example.com', expected=1)
    assert not fixture.actions('useradd')

    # Refuse custom files containing unrelated server blocks without editing.
    fixture = server('unrelated-block')
    config = fixture.site('example.com')
    with config.open('a') as stream:
        stream.write('server {\n    server_name unrelated.example.com;\n}\n')
    original = config.read_bytes()
    fixture.run('site.sh', 'example.com', '--alias', 'admin.example.com', expected=1)
    assert config.read_bytes() == original
    assert not fixture.actions('nginx')

    # Failed validation/reloads restore the exact original file.
    for failure in ('FAIL_NGINX', 'FAIL_SYSTEMCTL'):
        fixture = server(f'rollback-{failure}')
        config = fixture.site('example.com')
        original = config.read_bytes()
        fixture.run('site.sh', 'example.com', '--alias', 'admin.example.com', expected=1,
                    **{failure: '2' if failure == 'FAIL_NGINX' else '1'})
        assert config.read_bytes() == original
        assert list(fixture.available.glob('*.backup.*'))[0].read_bytes() == original
        assert fixture.actions('systemctl')[-1] == ['reload', 'nginx']

    fixture = server('failed-certbot')
    fixture.site('example.com')
    fixture.run('https.sh', 'example.com', 'you@example.com', expected=23, FAIL_CERTBOT='yes')
    assert not fixture.actions('systemctl')

    fixture = server('failed-nginx')
    fixture.site('example.com')
    fixture.run('https.sh', 'example.com', 'you@example.com', expected=1, FAIL_NGINX='1')
    assert not fixture.actions('certbot')

print('Site creation, aliases, HTTPS domain coverage, validation, and rollback checks passed.')
PY

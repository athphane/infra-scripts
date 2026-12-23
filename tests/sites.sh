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

        for name in ('site.sh', 'https.sh', 'lib/nginx-sites.sh'):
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
if command == 'php':
    print('8.4')
if command in ('nginx', 'systemctl'):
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

#!/usr/bin/env bash
# Exercise real rendering, idempotency and rollback in an isolated filesystem.
set -euo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location('performance', repo / 'scripts/lib/web-performance.py')
performance = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(performance)

# The one-year rule is deliberately narrower than all static-looking URLs.
patterns = re.findall(r"^location ~\* '(.+)' \{$", performance.ASSETS, re.MULTILINE)
immutable, static = [re.compile(pattern, re.IGNORECASE) for pattern in patterns]
assert immutable.search('/build/assets/app-BPHkboHJ.css')
assert immutable.search('/build/assets/app-1234_abCD.js')
assert not immutable.search('/build/assets/app.css')
for path in ('/login', '/api/reports/data.json', '/storage/upload.jpg',
             '/build/assets/image.php', '/images/avatar.php'):
    assert not immutable.search(path)
    assert not static.search(path)
assert static.search('/js/filament/app.js')
assert 'always' not in performance.ASSETS
assert 'fastcgi_cache' not in performance.ASSETS
assert performance.ASSETS.count('add_header_inherit merge;') == 2

with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    scripts = root / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)
    for name in ('web-performance.sh', 'lib/web-performance.py'):
        path = scripts / name
        text = path.read_text()
        for prefix in ('/etc/', '/usr/lib/', '/root/'):
            text = text.replace(prefix, str(root) + prefix)
        path.write_text(text)
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')

    for name in ('etc/nginx/conf.d', 'etc/nginx/sites-available', 'etc/nginx/sites-enabled',
                 'etc/php/8.4/fpm/conf.d', 'usr/lib/nginx/modules', 'root', 'bin'):
        (root / name).mkdir(parents=True)
    for name in ('filter', 'static'):
        (root / f'usr/lib/nginx/modules/ngx_http_brotli_{name}_module.so').touch()
    main = root / 'etc/nginx/nginx.conf'
    main.write_text('events {}\nhttp { include ' + str(root) + '/etc/nginx/conf.d/*.conf; }\n')
    site = root / 'etc/nginx/sites-available/example.com'
    original_site = 'server {\n    root /srv/www/example.com/public;\n    location / { try_files $uri /index.php; }\n}\n'
    site.write_text(original_site)
    (root / 'etc/nginx/sites-enabled/example.com').symlink_to(site)

    mock = '''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
root = Path(os.environ['TEST_ROOT'])
name = Path(sys.argv[0]).name
if '-m' in sys.argv:
    print('Zend OPcache')
    # Early-exit grep must not cause a SIGPIPE false negative under pipefail.
    print('other module\\n' * 20000)
with (root / 'actions').open('a') as stream:
    stream.write(name + ' ' + ' '.join(sys.argv[1:]) + '\\n')
if name == 'nginx' and '-t' in sys.argv:
    counter = root / 'nginx-count'
    count = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(count))
    if os.environ.get('FAIL_TEST') == str(count):
        sys.exit(9)
if name == 'systemctl' and os.environ.get('FAIL_RELOAD'):
    marker = root / 'failed-reload'
    if sys.argv[1:] == ['reload', 'nginx'] and not marker.exists():
        marker.touch()
        sys.exit(7)
'''
    for command in ('nginx', 'php-fpm8.4', 'systemctl'):
        path = root / 'bin' / command
        path.write_text(mock)
        path.chmod(0o755)

    environment = dict(os.environ, PATH=str(root / 'bin') + ':' + os.environ['PATH'],
                       TEST_ROOT=str(root), INFRA_STATE_DIR=str(root / 'state'))

    def run(success=True, **extra):
        (root / 'nginx-count').unlink(missing_ok=True)
        result = subprocess.run(['bash', str(scripts / 'web-performance.sh'), '8.4', 'example.com'],
                                text=True, capture_output=True, env={**environment, **extra})
        assert (result.returncode == 0) == success, result
        return result

    original_main = main.read_bytes()
    run(False, FAIL_TEST='2')
    assert main.read_bytes() == original_main
    assert site.read_text() == original_site
    assert not (root / 'etc/nginx/conf.d/infra-performance.conf').exists()

    run()
    managed = [main, site, root / 'etc/nginx/conf.d/infra-performance.conf',
               root / 'etc/nginx/snippets/infra-static-assets.conf',
               root / 'etc/php/8.4/fpm/conf.d/99-infra-performance.ini']
    baseline = {path: path.read_bytes() for path in managed}
    run()
    assert all(path.read_bytes() == contents for path, contents in baseline.items())
    run(False, FAIL_RELOAD='1')
    assert all(path.read_bytes() == contents for path, contents in baseline.items())
    settings = managed[-1].read_text()
    assert 'opcache.validate_timestamps=1' in settings
    assert 'opcache.validate_permission=1' in settings
    assert 'xdebug.mode=off' in settings

    # Refuse unsupported custom layouts and restore the existing configuration.
    custom = original_site.replace('    location /', '    location /images/ { }\n    location /')
    site.write_text(custom)
    run(False)
    assert site.read_text() == custom
    assert main.read_bytes() == baseline[main]

print('Performance rendering, cache boundaries, idempotency and rollback checks passed.')
PY

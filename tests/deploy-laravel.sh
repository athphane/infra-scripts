#!/usr/bin/env bash
# Exercise real local Git updates, deployment locking and mocked app tooling.
# Requires Python 3, OpenSSL, Git, flock and Node. Webhook tests use loopback only.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import hashlib
import hmac
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
import ssl
import threading
import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])

with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    mocks = work / 'bin'
    mocks.mkdir()
    origin = work / 'origin.git'
    writer = work / 'writer'
    project = work / 'app'
    events_file = work / 'events.jsonl'
    failure_file = work / 'fail'
    entry = work / 'deploy-laravel.sh'

    # Only the fixture copy substitutes PHP, allowing tests without PHP installed.
    source = (repo / 'scripts/deploy-laravel.sh').read_text()
    source = source.replace('php_binary=/usr/bin/php$version',
                            'php_binary=$FIXTURE_BIN/php$version')
    if os.geteuid() == 0:
        refused = subprocess.run(
            ['bash', str(repo / 'scripts/deploy-laravel.sh'), str(project), 'main', '8.4'],
            text=True, capture_output=True,
        )
        assert refused.returncode == 1 and 'non-root site owner' in refused.stderr
        source = source.replace('[[ $EUID != 0 ]]', 'true')
    entry.write_text(source)

    environment = dict(
        os.environ,
        PATH=f'{mocks}:' + os.environ['PATH'],
        XDG_CONFIG_HOME=str(work),
        DEPLOY_REPORT_CONFIG='',
        FIXTURE_BIN=str(mocks),
        FIXTURE_EVENTS=str(events_file),
        FIXTURE_FAILURE=str(failure_file),
        GIT_CONFIG_NOSYSTEM='1',
        GIT_CONFIG_GLOBAL=os.devnull,
        GIT_AUTHOR_NAME='Deployment test',
        GIT_AUTHOR_EMAIL='deploy@example.com',
        GIT_COMMITTER_NAME='Deployment test',
        GIT_COMMITTER_EMAIL='deploy@example.com',
    )

    def git(directory, *arguments):
        return subprocess.check_output(
            ['git', '-C', str(directory), *arguments],
            env=environment, text=True, stderr=subprocess.PIPE,
        ).strip()

    subprocess.run(['git', 'init', '-q', '--bare', str(origin)],
                   env=environment, check=True)
    subprocess.run(['git', 'init', '-q', '-b', 'main', str(writer)],
                   env=environment, check=True)
    files = {
        'artisan': '<?php\n',
        'composer.json': '{}\n',
        'composer.lock': '{}\n',
        'package.json': json.dumps({'scripts': {'build': 'vite build'}}) + '\n',
        'package-lock.json': '{}\n',
        '.gitignore': '.env\nvendor/\nnode_modules/\npublic/build/\n',
        'version.txt': 'first\n',
    }
    for name, content in files.items():
        (writer / name).write_text(content)
    git(writer, 'add', '.')
    git(writer, 'commit', '-qm', 'Initial app')
    git(writer, 'remote', 'add', 'origin', str(origin))
    git(writer, 'push', '-qu', 'origin', 'main')
    subprocess.run(['git', 'clone', '-q', '--branch', 'main', str(origin), str(project)],
                   env=environment, check=True)
    dotenv = project / '.env'
    dotenv.write_text('APP_KEY=preserve-this-key\n')
    dotenv.chmod(0o600)
    original_dotenv = dotenv.read_bytes()

    # PHP and npm record their invocations and can fail one selected stage. Node
    # remains real so package.json validation is exercised rather than mocked.
    tool_source = '''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import shutil
import sys

name = Path(sys.argv[0]).name
arguments = sys.argv[1:]
if name.startswith('php'):
    if arguments and Path(arguments[0]).name == 'composer':
        stage = 'composer'
    else:
        stage = arguments[1]
else:
    stage = 'npm ' + ' '.join(arguments)

php = shutil.which('php')
event = {
    'stage': stage,
    'args': arguments,
    'cwd': os.getcwd(),
    'php': php,
    'php_target': os.path.realpath(php),
}
with open(os.environ['FIXTURE_EVENTS'], 'a') as output:
    output.write(json.dumps(event) + '\\n')

failure = Path(os.environ['FIXTURE_FAILURE'])
if failure.exists() and failure.read_text() == stage:
    sys.exit(23)
'''
    for name in ('php8.4', 'php8.5', 'npm'):
        executable = mocks / name
        executable.write_text(tool_source)
        executable.chmod(0o755)
    (mocks / 'composer').write_text('fixture Composer binary\n')
    (mocks / 'composer').chmod(0o755)

    def events():
        return [json.loads(line) for line in events_file.read_text().splitlines()]

    def run(*arguments, expected=0):
        events_file.write_text('')
        result = subprocess.run(
            ['bash', str(entry), *(arguments or (str(project), 'main', '8.4'))],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode == expected, result
        assert dotenv.read_bytes() == original_dotenv
        assert dotenv.stat().st_mode & 0o777 == 0o600
        for event in events():
            assert event['cwd'] == str(project)
            # Temporary PHP selection must be cleaned on success and failure.
            assert not Path(event['php']).parent.exists()
        return result

    def publish(name, content):
        (writer / name).write_text(content)
        git(writer, 'add', '--', name)
        git(writer, 'commit', '-qm', f'Update {name}')
        git(writer, 'push', '-q', 'origin', 'main')

    # Invalid inputs and missing app prerequisites fail before touching Git/tooling.
    for arguments in (
        (str(project),),
        (str(project), 'main', '8.4', '--unknown'),
        (str(project), 'main', '8.4', '--queue-restart', '--horizon-terminate'),
        ('relative/path', 'main', '8.4'),
        (str(project), 'bad..branch', '8.4'),
        (str(project), 'main', '8.4;echo'),
        (str(project), 'main', '9.9'),
        (str(project), 'staging', '8.4'),
        (str(work), 'main', '8.4'),
    ):
        run(*arguments, expected=1)
        assert not events()

    missing_env = work / '.env.saved'
    dotenv.rename(missing_env)
    rejected = subprocess.run(
        ['bash', str(entry), str(project), 'main', '8.4'],
        env=environment, text=True, capture_output=True,
    )
    missing_env.rename(dotenv)
    assert rejected.returncode == 1 and 'existing Laravel app' in rejected.stderr

    # A real fast-forward updates the app and preserves the production environment.
    publish('version.txt', 'second\n')
    deployed_sha = git(writer, 'rev-parse', 'HEAD')
    result = run()
    assert deployed_sha in result.stdout
    assert git(project, 'rev-parse', 'HEAD') == deployed_sha
    default_stages = ['composer', 'npm ci --include=dev', 'npm run build', 'optimize']
    assert [event['stage'] for event in events()] == default_stages
    assert events()[0]['args'][1:] == [
        'install', '--no-dev', '--no-interaction', '--prefer-dist', '--optimize-autoloader',
    ]
    assert all(event['php_target'] == str(mocks / 'php8.4') for event in events())
    assert git(project, 'status', '--porcelain') == ''

    # A newer push cannot change which revision an eligible workflow deploys.
    publish('queued.txt', 'unmarked follow-up')
    environment['DEPLOY_COMMIT_SHA'] = deployed_sha
    run()
    assert git(project, 'rev-parse', 'HEAD') == deployed_sha
    del environment['DEPLOY_COMMIT_SHA']

    # A no-change rerun repairs dependencies/builds too; opt-ins preserve ordering.
    run(str(project), 'main', '8.5', '--migrate', '--queue-restart')
    assert [event['stage'] for event in events()] == [
        *default_stages[:3], 'migrate', 'optimize', 'queue:restart',
    ]
    assert events()[3]['args'] == ['artisan', 'migrate', '--force', '--no-interaction']
    assert all(event['php_target'] == str(mocks / 'php8.5') for event in events())
    run(str(project), 'main', '8.4', '--horizon-terminate')
    assert [event['stage'] for event in events()] == [*default_stages, 'horizon:terminate']

    # Each failed stage stops later work, preserves its status and releases locks.
    all_stages = [*default_stages[:3], 'migrate', 'optimize', 'queue:restart']
    for index, stage in enumerate(all_stages):
        failure_file.write_text(stage)
        run(str(project), 'main', '8.4', '--migrate', '--queue-restart', expected=23)
        assert [event['stage'] for event in events()] == all_stages[:index + 1]
    failure_file.unlink()
    run()

    # Real locks also reject manual concurrent invocations, without deleting them.
    lock = project / '.git/infra-deploy.lock'
    inode = lock.stat().st_ino
    with lock.open('w') as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert 'Another deployment' in run(expected=1).stderr
        assert not events()
    run()
    assert lock.stat().st_ino == inode

    (project / 'version.txt').write_text('local edit\n')
    assert 'local changes' in run(expected=1).stderr
    git(project, 'restore', 'version.txt')
    (project / 'untracked.txt').touch()
    assert 'local changes' in run(expected=1).stderr
    (project / 'untracked.txt').unlink()
    git(project, 'checkout', '-q', '--detach')
    assert 'Detached HEAD' in run(expected=1).stderr
    git(project, 'checkout', '-q', 'main')

    # No reset/force-pull: local commits, even when only ahead, are refused.
    (project / 'local.txt').write_text('local commit\n')
    git(project, 'add', 'local.txt')
    git(project, 'commit', '-qm', 'Local commit')
    assert 'ahead of or diverged' in run(expected=1).stderr
    assert not events()
    publish('version.txt', 'third\n')
    assert 'ahead of or diverged' in run(expected=1).stderr
    # Reset is limited to this disposable fixture, never production code.
    git(project, 'reset', '--hard', deployed_sha)
    run()

    # Reject an incoming tracked .env before a merge can overwrite ignored secrets.
    (writer / '.env').write_text('APP_KEY=incorrect\n')
    git(writer, 'add', '-f', '.env')
    git(writer, 'commit', '-qm', 'Accidentally track environment')
    git(writer, 'push', '-q', 'origin', 'main')
    before_sha = git(project, 'rev-parse', 'HEAD')
    assert 'incoming commit tracks .env' in run(expected=1).stderr
    assert git(project, 'rev-parse', 'HEAD') == before_sha
    assert not events()
    git(writer, 'rm', '.env')
    git(writer, 'commit', '-qm', 'Remove environment from Git')
    git(writer, 'push', '-q', 'origin', 'main')
    run()

    # New commits changing package managers or removing the build script stop
    # before installing anything, even if the previous commit was a valid app.
    publish('package.json', json.dumps({
        'packageManager': 'pnpm@10.0.0', 'scripts': {'build': 'vite build'},
    }))
    assert 'another manager' in run(expected=1).stderr
    assert not events()
    publish('package.json', '{}\n')
    assert 'define a build script' in run(expected=1).stderr
    publish('package.json', files['package.json'])
    run()

    # Verify real HTTPS delivery and the signature over the exact posted bytes.
    helper = work / 'lib/deploy-report.py'
    helper.parent.mkdir()
    shutil.copyfile(repo / 'scripts/lib/deploy-report.py', helper)
    certificate = work / 'certificate.pem'
    key = work / 'key.pem'
    subprocess.run([
        'openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
        '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1',
        '-keyout', str(key), '-out', str(certificate),
    ], check=True, capture_output=True)
    messages = []

    class Receiver(BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers['Content-Length']))
            messages.append((json.loads(body), self.headers, body))
            self.send_response(503 if self.path == '/unavailable' else 204)
            self.end_headers()

        def log_message(self, *args):
            pass

    with HTTPServer(('127.0.0.1', 0), Receiver) as receiver:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(certificate, key)
        receiver.socket = tls.wrap_socket(receiver.socket, server_side=True)
        threading.Thread(target=receiver.serve_forever, daemon=True).start()
        config = work / 'report.json'
        settings = {
            'url': f'https://127.0.0.1:{receiver.server_port}/messages',
            'secret': 'fixture-secret', 'app': 'demo', 'environment': 'staging',
            'context': {'team': 'web'},
        }
        config.write_text(json.dumps(settings))
        environment.update(DEPLOY_REPORT_CONFIG=str(config), SSL_CERT_FILE=str(certificate),
                           no_proxy='127.0.0.1', GITHUB_SHA='trigger-revision',
                           DEPLOY_REPORT_CONTEXT_JSON='{"ticket": 42}')

        previous = git(project, 'rev-parse', 'HEAD')
        publish('version.txt', 'reporting test')
        result = run()
        assert len(messages) == 2, result.stderr
        start, end = [event for event, _, _ in messages]
        assert start['type'] == 'deployment.started' and end['type'] == 'deployment.succeeded'
        assert start['correlation_id'] == end['correlation_id'] and start['id'] != end['id']
        assert end['context'] == {'team': 'web', 'ticket': 42}
        data = end['data']
        assert data['github']['sha'] == 'trigger-revision'
        assert data['git']['before_sha'] == previous
        assert data['git']['incoming_commits'] == 1
        assert data['git']['target_sha'] == data['git']['checkout_sha'] == git(writer, 'rev-parse', 'HEAD')
        assert data['git']['commit']['subject'] == 'Update version.txt'
        assert data['duration_seconds'] >= 0 and data['exit_code'] == 0
        assert data['timeline'][-1]['stage'] == 'optimize'
        for _, headers, body in messages:
            assert headers['User-Agent'] == 'infra-scripts-deploy-reporter/1.0'
            expected = hmac.new(b'fixture-secret', body, hashlib.sha256).hexdigest()
            assert headers['X-Hub-Signature-256'] == 'sha256=' + expected
            assert b'fixture-secret' not in body and b'preserve-this-key' not in body

        failure_file.write_text('npm run build')
        run(expected=23)
        failed = messages[-1][0]
        assert failed['type'] == 'deployment.failed' and failed['data']['exit_code'] == 23
        assert failed['data']['stage'] == 'asset_build'
        assert failed['correlation_id'] != end['correlation_id']

        settings['url'] = settings['url'].replace('/messages', '/unavailable')
        config.write_text(json.dumps(settings))
        assert 'HTTP 503' in run(expected=23).stderr
        failure_file.unlink()
        assert 'HTTP 503' in run().stderr
        receiver.shutdown()

    # The production script never writes a checkout-local SSH override.
    override = subprocess.run(
        ['git', '-C', str(project), 'config', '--local', '--get', 'core.sshCommand'],
        env=environment, capture_output=True,
    )
    assert override.returncode == 1

print('Laravel deployment tests passed.')
PY

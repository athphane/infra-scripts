#!/usr/bin/env bash
# Isolated Supervisor orchestration and Laravel preflight tests; no app workers.
# Optional: SUPERVISOR_TEST_PYTHON=/path/to/python with supervisor installed
# validates generated files using Supervisor's actual configuration parser.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$repo_dir" <<'PY'
import getpass
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])

with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    scripts = work / 'scripts'
    shutil.copytree(repo / 'scripts', scripts)
    mocks = work / 'bin'
    mocks.mkdir()
    project = work / 'app'
    (project / 'bootstrap').mkdir(parents=True)
    home = work / 'home'
    home.mkdir()
    for name in ('artisan', 'composer.json', 'bootstrap/app.php'):
        (project / name).touch()
    config_directory = work / 'conf.d'
    config_directory.mkdir()
    log_parent = work / 'logs'
    log_parent.mkdir()
    main = work / 'supervisord.conf'
    main.write_text(f'[supervisord]\n[include]\nfiles={config_directory}/*.conf\n')
    events = work / 'events'

    # Redirect only the copied fixture's host paths and privileged operations.
    with (scripts / 'common.sh').open('a') as stream:
        stream.write('\nrequire_root() { :; }\n')
    entry = scripts / 'laravel-worker.sh'
    source = entry.read_text()
    for old, new in (
        ('php_binary=/usr/bin/php$version', f'php_binary={mocks}/php$version'),
        ('/etc/supervisor/supervisord.conf', str(main)),
        ('/etc/supervisor/conf.d', str(config_directory)),
        ('/var/log/supervisor', str(log_parent)),
    ):
        source = source.replace(old, new)
    entry.write_text(source)

    def executable(name, body):
        path = mocks / name
        path.write_text('#!/bin/bash\nset -euo pipefail\n' + body + '\n')
        path.chmod(0o755)

    executable('id', '[[ ${@: -1} != root ]] && echo 1001 || echo 0')
    executable('getent', f"echo 'site:x:1001:1001::{home}:/bin/bash'")
    executable('runuser', '''
[[ $1 == -u && $2 == site && $3 == -- ]]
shift 3
exec "$@"
''')
    executable('chown', ':')
    executable('install', '''
arguments=()
while (( $# > 0 )); do
    case $1 in
        -o|-g) shift 2 ;;
        *) arguments+=("$1"); shift ;;
    esac
done
exec /usr/bin/install "${arguments[@]}"
''')
    executable('systemctl', f'''
printf 'systemctl %s\\n' "$*" >> '{events}'
[[ ! -e '{work}/daemon-stopped' ]]
''')
    executable('php8.4', f'''
[[ $HOME == '{home}' && $USER == site && $LOGNAME == site ]]
[[ $PATH == /usr/local/bin:/usr/bin:/bin ]]
printf '%s\\n' "$@" > '{work}/php-arguments'
cat > '{work}/helper-stream'
[[ ! -e '{work}/preflight-error' ]]
''')
    executable('supervisorctl', f'''
[[ $1 == -c && $2 == '{main}' ]]
shift 2
printf 'ctl %s\\n' "$*" >> '{events}'
case $1 in
    reread)
        [[ ! -e '{work}/reread-error' ]] || exit 2
        ;;
    update)
        [[ $# == 2 && $2 == infra-laravel-site-* ]]
        [[ ! -e '{work}/update-error' ]] || exit 2
        ;;
    status)
        group=${{2%:*}}
        if [[ -e '{work}/health-error' ]]; then
            echo "$group:worker FATAL exited too quickly"
            exit 3
        fi
        count=$(sed -n 's/^numprocs=//p' '{config_directory}/'"$group.conf")
        for ((number=0; number<count; number++)); do
            printf '%s:%s_%02d RUNNING pid 123, uptime 0:00:10\\n' "$group" "$group" "$number"
        done
        ;;
    *) exit 98 ;;
esac
''')

    state = work / 'state'
    environment = dict(os.environ, PATH=f'{mocks}:' + os.environ['PATH'], INFRA_STATE_DIR=str(state))

    def run(*options, expected=0, arguments=None):
        args = arguments or ['site', str(project), '8.4', 'redis']
        result = subprocess.run(
            ['bash', str(entry), *args, *options],
            env=environment, text=True, capture_output=True,
        )
        assert result.returncode == expected, result
        return result

    def backups():
        return set((state / 'backups').glob('*.conf.*'))

    default_config = config_directory / 'infra-laravel-site-default.conf'
    for options in (
        ('--processes', '0'), ('--timeout', '60', '--stopwaitsecs', '60'),
        ('--timeout', '08'), ('--tries', '-1'), ('--processes', '999999999999'),
        ('--name', '../escape'), ('--queue', 'default;evil'),
        ('--queue', 'default,,high'), ('--sleep', '3\nnumprocs=9'),
        ('--memory', '0'), ('--visibility-timeout', '0'), ('--unknown', 'x'),
        ('--timeout',),
    ):
        run(*options, expected=1)
    run(expected=1, arguments=['root', str(project), '8.4', 'redis'])
    run(expected=1, arguments=['site', str(project), '8.4', '--bad'])
    run(expected=1, arguments=['site', '/tmp/unsafe%path', '8.4', 'redis'])
    assert not default_config.exists()

    (work / 'preflight-error').touch()
    run(expected=1)
    assert not default_config.exists()
    (work / 'preflight-error').unlink()

    # Defaults, user identity, signal handling, separate rotated logs and scope.
    run('--processes', '2', '--queue', 'high,default')
    generated = default_config.read_text()
    for setting in (
        'user=site', 'numprocs=2', 'autorestart=true', 'stopasgroup=true',
        'killasgroup=true', 'stopwaitsecs=3600', 'umask=027',
        '--queue=high,default', '--timeout=60', '--tries=3', '--max-time=3600',
        '%(process_num)02d.log', 'stdout_logfile_maxbytes=10MB',
    ):
        assert setting in generated, setting
    assert (work / 'helper-stream').read_bytes() == (repo / 'scripts/lib/laravel-worker-preflight.php').read_bytes()
    assert (work / 'php-arguments').read_text().splitlines()[1:] == [str(project), 'redis', '60', '']
    assert 'ctl update infra-laravel-site-default\n' in events.read_text()
    assert 'ctl update all' not in events.read_text()
    assert 'restart' not in events.read_text()
    assert default_config.stat().st_mode & 0o777 == 0o644
    assert (log_parent / 'infra-laravel-site-default').stat().st_mode & 0o777 == 0o700

    parser_python = os.environ.get('SUPERVISOR_TEST_PYTHON')
    if parser_python:
        # Parse the generated file and smoke-test Supervisor with harmless dummy
        # processes, using the local UID and a private temporary UNIX socket.
        parser_config = work / 'parser.conf'
        parser_config.write_text('[supervisord]\n' + generated.replace('user=site\n', f'user={getpass.getuser()}\n'))
        subprocess.run([parser_python, '-c', r"""
from pathlib import Path
from supervisor.options import ServerOptions
from supervisor.xmlrpc import SupervisorTransport
from xmlrpc.client import ServerProxy
import os
import re
import signal
import subprocess
import sys
import time

options = ServerOptions()
options.realize(args=['-c', sys.argv[1]])
group = options.process_group_configs[0]
assert len(group.process_configs) == 2
for process in group.process_configs:
    assert process.stopasgroup and process.killasgroup
    assert process.stopwaitsecs == 3600
    assert process.environment['USER'] == 'site'
assert len({p.stdout_logfile for p in group.process_configs}) == 2

work = Path(sys.argv[1]).parent
worker = work / 'dummy-worker.py'
worker.write_text('import time\nprint("dummy ready", flush=True)\ntime.sleep(300)\n')
socket = work / 'supervisor.sock'
smoke = work / 'smoke.conf'
program_config = Path(sys.argv[1]).read_text().replace('[supervisord]\n', '')
program_config = re.sub('^command=.*$', f'command={sys.executable} {worker}', program_config, flags=re.M)
smoke.write_text(f'''
[unix_http_server]
file={socket}
[supervisord]
logfile={work}/supervisord.log
pidfile={work}/supervisord.pid
childlogdir={work}
[rpcinterface:supervisor]
supervisor.rpcinterface_factory=supervisor.rpcinterface:make_main_rpcinterface
[supervisorctl]
serverurl=unix://{socket}
''' + program_config)

def rpc_client():
    transport = SupervisorTransport(None, None, f'unix://{socket}')
    return ServerProxy('http://localhost', transport=transport)

rpc = rpc_client()
daemon = subprocess.Popen(
    [sys.executable, '-m', 'supervisor.supervisord', '-n', '-c', str(smoke)],
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
)

def wait_for_workers(count, old_pid=None):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        try:
            processes = rpc_client().supervisor.getAllProcessInfo()
            if len(processes) == count and all(p['statename'] == 'RUNNING' for p in processes):
                if old_pid is None or all(p['pid'] != old_pid for p in processes):
                    return processes
        except OSError:
            pass
        time.sleep(0.05)
    raise AssertionError('Dummy Supervisor workers failed to reach RUNNING')

try:
    workers = wait_for_workers(2)
    daemon_pid = rpc.supervisor.getPID()
    old_pid = workers[0]['pid']
    os.kill(old_pid, signal.SIGTERM)
    wait_for_workers(2, old_pid)

    # Apply a process-count change without restarting Supervisor.
    smoke.write_text(smoke.read_text().replace('numprocs=2', 'numprocs=1'))
    control = [sys.executable, '-m', 'supervisor.supervisorctl', '-c', str(smoke)]
    subprocess.run([*control, 'reread'], check=True, capture_output=True)
    subprocess.run([*control, 'update', group.name], check=True, capture_output=True)
    wait_for_workers(1)
    assert rpc.supervisor.getPID() == daemon_pid
finally:
    daemon.terminate()
    output, _ = daemon.communicate(timeout=10)
    assert daemon.returncode == 0, output
""", str(parser_config)], check=True)

    # Identical reruns preserve the inode/mtime and don't create backups.
    before_stat = default_config.stat()
    run('--processes', '2', '--queue', 'high,default')
    assert default_config.stat().st_ino == before_stat.st_ino
    assert default_config.stat().st_mtime_ns == before_stat.st_mtime_ns
    assert not backups()

    run('--processes', '3', '--queue', '{high},{default}', '--timeout', '65')
    assert 'numprocs=3' in default_config.read_text()
    backup = next(iter(backups()))
    assert backup.read_text() == generated
    assert backup.stat().st_mode & 0o777 == 0o600

    # Additional named groups are independent; unowned/symlinked configs stop.
    run('--name', 'emails', '--queue', 'emails', '--backoff', '10')
    emails = config_directory / 'infra-laravel-site-emails.conf'
    assert '--queue=emails' in emails.read_text()
    emails.write_text('[program:handwritten]\n')
    run('--name', 'emails', expected=1)
    assert emails.read_text() == '[program:handwritten]\n'
    emails.unlink()
    emails.symlink_to(default_config)
    run('--name', 'emails', expected=1)
    emails.unlink()

    # Parser rejection restores a changed config, or removes a new one.
    before = default_config.read_bytes()
    (work / 'reread-error').touch()
    run(expected=1)
    assert default_config.read_bytes() == before
    run('--name', 'rejected', expected=1)
    assert not (config_directory / 'infra-laravel-site-rejected.conf').exists()
    (work / 'reread-error').unlink()

    # Failed apply/health checks stay failures and retain configuration for diagnosis.
    (work / 'update-error').touch()
    run(expected=1)
    (work / 'update-error').unlink()
    (work / 'health-error').touch()
    run(expected=1)
    (work / 'health-error').unlink()
    record = json.loads((state / 'runs/laravel-worker-site-default.json').read_text())
    assert record['result'] == 'failed'
    assert not list(config_directory.glob('.laravel-worker.*'))

    # Exercise the standalone installer with mocked APT, without host changes.
    installer = scripts / 'install-supervisor.sh'
    installer.write_text(installer.read_text().replace('[[ -d /run/systemd/system ]]', 'true').replace('/etc/supervisor/supervisord.conf', str(main)))
    with (scripts / 'lib/packages.sh').open('a') as stream:
        stream.write(f'''
require_ubuntu() {{ :; }}
refresh_packages() {{ echo apt-update >> '{events}'; }}
install_packages() {{ echo "apt-install $*" >> '{events}'; }}
''')
    # Installer's pid probe is separate from the group-only control mock.
    executable('supervisorctl', '[[ $1 == -c && $3 == pid ]]\necho 123')
    result = subprocess.run(['bash', str(installer)], env=environment, capture_output=True, text=True)
    assert result.returncode == 0, result
    assert 'apt-install supervisor' in events.read_text()
    assert 'systemctl enable --now supervisor' in events.read_text()

print('Laravel worker generation, scoped updates, backups, rollback, health and installer checks passed.')

php = os.environ.get('PHP_TEST_BINARY') or shutil.which('php')
if not php:
    print('Skipping PHP preflight fixtures: no PHP CLI available.')
    sys.exit(0)

# Keep PHP fixtures within the workspace so container-backed PHP shims can read
# them too. These are fake Laravel bootstraps; no real app or queue is accessed.
with tempfile.TemporaryDirectory(prefix='.worker-preflight-', dir=repo) as temporary:
    app = Path(temporary)
    (app / 'vendor').mkdir()
    (app / 'vendor/autoload.php').write_text('<?php\n')
    (app / 'bootstrap').mkdir()
    (app / 'bootstrap/app.php').write_text('''<?php
return new class {
    public function make($name) { return $this; }
    public function bootstrap() {}
    public function get($key) {
        if ($key !== 'queue.connections.test') { return null; }
        return json_decode(file_get_contents(__DIR__.'/queue.json'), true);
    }
};
''')
    source = (repo / 'scripts/lib/laravel-worker-preflight.php').read_text()

    def preflight(configuration, *, timeout='60', visibility='', connection='test', expected=0):
        (app / 'bootstrap/queue.json').write_text(json.dumps(configuration))
        result = subprocess.run(
            [php, '/dev/stdin', str(app), connection, timeout, visibility],
            input=source, text=True, capture_output=True, cwd=repo,
        )
        assert result.returncode == expected, result
        return result

    for driver in ('database', 'redis', 'beanstalkd'):
        preflight({'driver': driver, 'retry_after': 90})
    preflight({'driver': 'redis', 'retry_after': 65})
    preflight({'driver': 'redis', 'retry_after': 64}, expected=1)
    preflight({'driver': 'redis', 'retry_after': 0}, expected=1)
    preflight({'driver': 'redis'}, expected=1)
    preflight({'driver': 'redis', 'retry_after': 90}, connection='missing', expected=1)
    for block_for in (0, '0'):
        preflight({'driver': 'redis', 'retry_after': 90, 'block_for': block_for}, expected=1)
    preflight({'driver': 'redis', 'retry_after': 90, 'block_for': 5})
    for driver in ('sync', 'null', 'deferred', 'background', 'failover', 'custom'):
        preflight({'driver': driver, 'retry_after': 90}, expected=1)
    preflight({'driver': 'sqs'}, expected=1)
    preflight({'driver': 'sqs'}, visibility='90')
    preflight({'driver': 'sqs'}, visibility='60', expected=1)
    preflight({'driver': 'database', 'retry_after': 90}, visibility='90', expected=1)
    (app / 'bootstrap/app.php').write_text('<?php throw new Exception("private details");')
    result = preflight({'driver': 'redis', 'retry_after': 90}, expected=1)
    assert 'private details' not in result.stdout + result.stderr

print('Effective Laravel connection, retry/visibility timing, Redis blocking and bootstrap failure checks passed.')
PY

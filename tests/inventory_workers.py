"""Offline tests for the Supervisor inventory."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts/lib'))
from inventory import workers


class WorkerInventory(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.directory = self.root / 'etc/supervisor/conf.d'
        self.directory.mkdir(parents=True)
        self.site = {'user': 'app', 'path': '/srv/www/example.com', 'type': 'php'}
        self.sites = [self.site, {'type': 'proxy'}]

        runner = patch.object(workers.subprocess, 'run')
        self.run_command = runner.start()
        self.addCleanup(runner.stop)

    def configure(self, name='default', count=2, path='/srv/www/example.com', extra=''):
        program = f'infra-laravel-app-{name}'
        file = self.directory / f'{program}.conf'
        file.write_text(f"""# Managed by infra-scripts laravel-worker: app/{name}
[program:{program}]
process_name=%(program_name)s_%(process_num)02d
directory={path}
command=/usr/bin/php8.4 {path}/artisan queue:work redis {extra} --sleep=3
user=app
numprocs={count}
""")
        return program

    def test_partial_outage(self):
        program = self.configure(extra='--queue=high,default')
        self.configure(name='notifications', count=1)
        output = f"""{program}:{program}_00    RUNNING   pid 123, uptime 1 day, 0:12:34
{program}:{program}_01    FATAL     private error
other:other_00            RUNNING   pid 456, uptime 0:00:00
"""
        self.run_command.return_value = subprocess.CompletedProcess([], 3, output)
        workers.attach(self.sites, self.root)

        self.run_command.assert_called_once()
        first, second = self.site['workers']
        self.assertEqual(first['running'], 1)
        self.assertEqual(first['expected'], 2)
        self.assertEqual(first['queue'], 'high,default')
        self.assertIn('pid 123, uptime 1 day, 0:12:34', first['processes'][0])
        self.assertIn('FATAL', first['processes'][1])
        self.assertNotIn('private', str(first))
        self.assertEqual(second['running'], 0)
        self.assertEqual(second['queue'], 'connection default')
        self.assertEqual(self.sites[1]['workers'], [])

    def test_unavailable_supervisor(self):
        self.configure()
        self.run_command.side_effect = subprocess.TimeoutExpired('supervisorctl', 5)
        workers.attach(self.sites, self.root)
        self.assertTrue(self.site['workers_error'])
        self.assertIsNone(self.site['workers'][0]['running'])

    def test_invalid_or_unrelated_configs(self):
        self.configure(name='invalid', count=-1)
        self.configure(name='other', path='/srv/www/other.example.com')
        (self.directory / 'infra-laravel-app-custom.conf').write_text('[program:custom]')
        (self.directory / 'infra-laravel-app-broken.conf').symlink_to('/dev/null')
        workers.attach(self.sites, self.root)
        self.assertEqual(self.site['workers'], [])
        self.assertTrue(self.site['workers_error'])
        self.run_command.assert_not_called()


if __name__ == '__main__':
    unittest.main()

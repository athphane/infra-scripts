"""Exercise scheduler discovery without touching host crontabs or running PHP."""

import subprocess
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts/lib'))
from inventory import schedules


SITE = dict(user='app', path='/srv/www/example.com', php='8.4', laravel=True)
TABLE = """# BEGIN infra-scripts laravel-scheduler
* * * * * cd '/srv/www/example.com' && /usr/bin/php8.4 artisan schedule:run >> /dev/null 2>&1
# END infra-scripts laravel-scheduler
"""


class ScheduleTests(unittest.TestCase):
    @patch.object(schedules.subprocess, 'run')
    def test_configured_and_inactive_cron(self, run):
        run.side_effect = [
            subprocess.CompletedProcess([], 3, stdout='inactive\n'),
            subprocess.CompletedProcess([], 0, stdout=TABLE),
        ]
        sites = [SITE.copy(), {'laravel': False}]
        schedules.attach(sites, Path('/'))
        self.assertEqual(sites[0]['scheduler'], 'Configured · cron inactive')
        self.assertEqual(sites[1]['scheduler'], '—')
        self.assertEqual(run.call_count, 2)

    @patch.object(schedules, '_cron_command')
    def test_unavailable_and_missing_are_distinct(self, command):
        command.return_value = subprocess.CompletedProcess([], 1, stderr='permission denied')
        self.assertIsNone(schedules._crontab('app', Path('/')))
        command.return_value = subprocess.CompletedProcess([], 1, stderr='no crontab for app\n')
        self.assertEqual(schedules._crontab('app', Path('/')), '')

    @patch.object(schedules, '_crontab')
    def test_detect_drift(self, read):
        for table, expected in [
            (TABLE, 'Configured · cron active'),
            (TABLE.replace('php8.4', 'php8.3'), 'Check crontab'),
            (TABLE.replace('example.com', 'example.org'), 'Check crontab'),
            (TABLE + TABLE, 'Check crontab'),
            (TABLE + '* * * * * php artisan schedule:run', 'Check crontab'),
            ('* * * * * php artisan schedule:run', 'Unmanaged'),
            ('# php artisan schedule:work', 'No user entry'),
            (None, 'Unknown'),
        ]:
            with self.subTest(table=table):
                read.return_value = table
                self.assertEqual(schedules._scheduler(SITE, Path('/'), 'active'), expected)

    @patch.object(schedules.pwd, 'getpwnam')
    @patch.object(schedules.subprocess, 'run')
    def test_artisan_identity_and_errors(self, run, lookup):
        lookup.return_value = SimpleNamespace(pw_uid=0)
        self.assertIn('root', schedules.tasks(SITE)[0])
        run.assert_not_called()

        lookup.return_value = SimpleNamespace(pw_uid=1001, pw_gid=1002, pw_dir='/home/app')
        run.return_value = subprocess.CompletedProcess([], 0, stdout='\nprune in 1h\x07\n')
        self.assertEqual(schedules.tasks(SITE), ['prune in 1h'])
        args, kwargs = run.call_args
        self.assertEqual(args[0][:3], ['/usr/bin/php8.4', 'artisan', 'schedule:list'])
        self.assertEqual(kwargs['user'], 1001)
        self.assertEqual(kwargs['group'], 1002)
        self.assertEqual(kwargs['extra_groups'], [])
        self.assertEqual(kwargs['cwd'], SITE['path'])
        self.assertEqual(kwargs['env']['HOME'], '/home/app')

        run.return_value = subprocess.CompletedProcess([], 1, stdout='private')
        self.assertIn('failed', schedules.tasks(SITE)[0])
        run.side_effect = subprocess.TimeoutExpired('php', 15)
        self.assertIn('timed out', schedules.tasks(SITE)[0])


if __name__ == '__main__':
    unittest.main()

"""Offline checks for backup age, configuration changes, scheduler exits and SSH."""

from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import infra
from inventory import monitor, schedules


class MonitorTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.site = {
            "user": "app", "path": "/srv/www/example.com", "domain": "example.com",
            "php": "8.3", "laravel": True,
        }

    def test_restore_never_refreshes_backup_time(self):
        runs = self.root / "runs"
        runs.mkdir()
        record = runs / "mysql-backup-app.json"
        now = datetime(2026, 1, 3, tzinfo=timezone.utc)
        run = {"result": "succeeded", "finished_at": "2026-01-02T23:00:00Z", "options": ["action=restore"]}
        record.write_text(json.dumps(run))
        self.assertIn("unknown", monitor.backups(self.root, now)[0])
        run["options"] = ["action=backup"]
        record.write_text(json.dumps(run))
        self.assertIn("1.0h ago", monitor.backups(self.root, now)[0])
        (self.root / "mysql-backup-app.last").write_text("2026-01-01T00:00:00Z")
        run["result"] = "failed"
        record.write_text(json.dumps(run))
        row = monitor.backups(self.root, now)[0]
        self.assertIn("48.0h ago", row)
        self.assertIn("failed", row)

    def test_baseline_records_only_hashes_and_detects_changes(self):
        nginx = self.root / "etc/nginx/sites-enabled/example.com"
        nginx.parent.mkdir(parents=True)
        nginx.write_text("private settings")
        worker = self.root / "etc/supervisor/conf.d/infra-laravel-app-default.conf"
        worker.parent.mkdir(parents=True)
        worker.touch()
        initial = monitor.snapshot(self.root)
        monitor.save(initial, self.root)
        baseline = self.root / monitor.BASELINE
        self.assertNotIn("private settings", baseline.read_text())
        self.assertEqual(baseline.stat().st_mode & 0o777, 0o600)
        nginx.write_text("updated settings")
        worker.unlink()
        cron = self.root / "var/spool/cron/crontabs/app"
        cron.parent.mkdir(parents=True)
        cron.write_text("# BEGIN infra-scripts laravel-scheduler")
        self.assertEqual(monitor.compare(monitor.snapshot(self.root), self.root), [
            "Changed  etc/nginx/sites-enabled/example.com",
            "Removed  etc/supervisor/conf.d/infra-laravel-app-default.conf",
            "Added    var/spool/cron/crontabs/app",
        ])

    def test_cancel_baseline(self):
        with patch.object(infra, "choose", side_effect=["Save baseline", "Cancel"]), \
                patch.object(infra, "page"), patch.object(monitor, "snapshot", return_value={}), \
                patch.object(monitor, "compare", return_value=[]), patch.object(monitor, "save") as save:
            infra.monitoring_menu([])
            save.assert_not_called()

    def test_scheduler_is_scoped_to_user_and_path(self):
        self.site["history_enabled"] = True
        rows = [
            {"MESSAGE": "/srv/www/example.com exit=7", "__REALTIME_TIMESTAMP": "1000000"},
            {"MESSAGE": "/srv/www/example.org exit=0", "__REALTIME_TIMESTAMP": "1000000"},
            {"MESSAGE": "private output", "__REALTIME_TIMESTAMP": "1000000"},
        ]
        output = "\n".join(json.dumps(row) for row in rows)
        with patch.object(schedules.pwd, "getpwnam") as account, \
                patch.object(schedules, "_cron_command") as command:
            account.return_value.pw_uid = 1001
            command.return_value = subprocess.CompletedProcess([], 0, output)
            self.assertEqual(schedules.history(self.site), ["1970-01-01 00:00:01 UTC   failed (exit 7)"])
            self.assertIn("_UID=1001", command.call_args.args)

    def test_failed_jobs_on_demand(self):
        with patch.object(schedules, "artisan", return_value=["failed job"]) as artisan:
            self.assertIn("failed job", infra.site_report(self.site, "failed"))
            artisan.assert_called_once_with(self.site, "queue:failed")

    def test_fleet_preserves_available_hosts(self):
        def ssh(command, **kwargs):
            self.assertEqual(command[-1], "sudo -n /usr/local/bin/infra monitor")
            self.assertIn("-oBatchMode=yes", command)
            if command[-2] == "offline":
                raise subprocess.TimeoutExpired(command, 30)
            return subprocess.CompletedProcess(command, 0, "report")

        with patch.object(monitor.subprocess, "run", side_effect=ssh) as run:
            output, success = monitor.fleet(["admin@example.com", "offline", "-oBadOption"])
            self.assertFalse(success)
            self.assertEqual(run.call_count, 2)
            self.assertIn("report", output)
            self.assertIn("SSH unavailable", output)
            self.assertIn("Invalid SSH destination", output)


if __name__ == "__main__":
    unittest.main()

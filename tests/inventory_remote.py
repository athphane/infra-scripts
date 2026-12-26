"""Exercise workstation commands using an isolated registry and simulated SSH."""

import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import infra
import remote


class RemoteTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        config = patch.dict(os.environ, XDG_CONFIG_HOME=directory.name)
        config.start()
        self.addCleanup(config.stop)
        user = patch.object(os, "geteuid", return_value=1000)
        user.start()
        self.addCleanup(user.stop)

    def invoke(self, *args):
        output = io.StringIO()
        with patch.object(sys, "argv", ["infra", *args]), contextlib.redirect_stdout(output):
            infra.main()
        return output.getvalue()

    def test_registry(self):
        self.invoke("servers", "add", "web", "admin@example.com", "--group", "prod")
        self.assertIn("prod", self.invoke("servers"))
        self.assertEqual(remote.registry_path().stat().st_mode & 0o777, 0o600)
        with self.assertRaises(ValueError):
            remote.add("web", "other", "default")
        self.assertEqual(remote.load()["web"]["ssh"], "admin@example.com")
        self.invoke("servers", "remove", "web")
        self.assertEqual(remote.load(), {})

    def test_invalid_entries(self):
        for host in ("-oOption", "bad host", "web\nQuit", "a;other"):
            with self.assertRaises(ValueError):
                remote.add("web", host, "default")
        remote.save({"web": {"ssh": "-t", "group": "default"}})
        with self.assertRaises(ValueError):
            remote.load()

    def test_picker_returns_after_dashboard(self):
        remote.add("web", "web-a", "default")
        row = remote.table(remote.load())[1][0]
        with patch.object(remote, "choose", side_effect=[row, "Quit"]), \
                patch.object(remote.shutil, "which", return_value="gum"), \
                patch.object(sys.stdin, "isatty", return_value=True), \
                patch.object(sys.stdout, "isatty", return_value=True), \
                patch.object(sys, "argv", ["infra"]), \
                patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as ssh:
            infra.main()
        ssh.assert_called_once_with([
            "ssh", "-t", "-oStrictHostKeyChecking=yes", "--", "web-a", "sudo /usr/local/bin/infra",
        ])

    def test_group_and_alias(self):
        remote.add("web", "web-a", "prod")
        remote.add("test", "web-b", "staging")
        site = {
            "domain": "example.com", "aliases": ["www.example.com"], "php": "8.4",
            "workers": [], "workers_error": "", "scheduler": "active", "backend": "listening",
        }
        report = json.dumps({"sites": [site]})
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, report)) as ssh:
            output = self.invoke("find", "www.example.com", "--group", "prod")
        self.assertIn("example.com", output)
        self.assertIn("PHP 8.4", output)
        self.assertEqual(ssh.call_count, 1)
        self.assertEqual(ssh.call_args.args[0][-2:], ["web-a", "sudo -n /usr/local/bin/infra inventory --json"])

    def test_partial_results(self):
        for name in ("online", "offline", "broken"):
            remote.add(name, name, "default")
        reports = {
            "online": ('{"sites":[]}', True),
            "offline": ("offline\x1b", False),
            "broken": ("invalid json", True),
        }
        with patch.object(remote, "snapshot", side_effect=lambda entry: reports[entry["ssh"]]):
            output, success = remote.overview(remote.load())
        self.assertFalse(success)
        self.assertIn("No enabled managed sites", output)
        self.assertIn("Invalid inventory", output)
        self.assertNotIn("\x1b", output)

    def test_scoped_reports_share_read_only_inventory(self):
        remote.add("web", "web-a", "production")
        remote.add("test", "web-b", "staging")
        group = {
            "name": "emails", "connection": "redis", "queue": "mail",
            "running": 1, "expected": 2, "processes": ["emails_00 RUNNING"],
        }
        site = {
            "domain": "example.com", "aliases": ["www.example.com"],
            "workers_error": "", "workers": [group], "laravel": True,
            "scheduler": "Configured · cron active", "history_enabled": True,
            "php": "8.4", "backend": "listening",
        }
        data = {"sites": [site], "services": {"nginx": "active", "cron": "failed"}}

        with patch.object(remote.monitor, "remote", return_value=(json.dumps(data), True)) as ssh:
            workers = self.invoke("workers", "www.example.com", "--group", "production")
            ssh.assert_called_once_with("web-a", inventory=True)
            schedules = self.invoke("schedules", "--all")
            services = self.invoke("services", "--all")
            self.assertEqual(self.invoke("sites", "--all"), self.invoke("overview"))

        self.assertIn("! 1/2 running", workers)
        self.assertIn("emails_00 RUNNING", workers)
        self.assertIn("queue mail", workers)
        self.assertEqual(schedules.count("history enabled"), 2)
        self.assertIn("Configured · cron active", schedules)
        self.assertEqual(services.count("cron   failed"), 2)
        self.assertTrue(all(call.kwargs == {"inventory": True} for call in ssh.call_args_list))

    def test_empty_and_unavailable_status(self):
        self.assertIn("unavailable", remote.service_report(None)[0])
        self.assertEqual(remote.schedule_report([{"laravel": False}]), ["No Laravel sites"])
        self.assertEqual(remote.worker_report([]), ["No managed worker groups"])
        site = {"domain": "example.com", "workers_error": "Supervisor unavailable", "workers": []}
        self.assertIn("Supervisor unavailable", remote.worker_report([site])[0])

    def test_bad_worker_report_keeps_other_hosts(self):
        servers = {"good": {"ssh": "web-a"}, "bad": {"ssh": "web-b"}}
        reports = {"web-a": '{"sites":[]}', "web-b": '{"sites":[{}]}'}
        with patch.object(remote, "snapshot", side_effect=lambda entry: (reports[entry["ssh"]], True)):
            output, success = remote.overview(servers, view="workers")
        self.assertFalse(success)
        self.assertIn("No managed worker groups", output)
        self.assertIn("Invalid inventory", output)

    def test_remote_worker_command_and_status(self):
        remote.add("web", "web-a", "production")
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 7)) as ssh, \
                self.assertRaises(SystemExit) as result:
            self.invoke("remote", "web", "worker-restart", "example.com", "mail")
        self.assertEqual(result.exception.code, 7)
        ssh.assert_called_once_with([
            "ssh", "-t", "-oStrictHostKeyChecking=yes", "--", "web-a",
            "sudo /usr/local/bin/infra manage worker-restart example.com mail",
        ])

    def test_invalid_operations_never_connect(self):
        remote.add("web", "web-a", "production")
        cases = [
            ("deploy", "example.com;exit"), ("worker-stop", "example.com", "*"),
            ("worker-start", "example.com"), ("doctor", "example.com"),
            ("deploy",), ("shell",), ("https", "example.com", "extra"),
        ]
        with patch.object(subprocess, "run") as ssh, contextlib.redirect_stderr(io.StringIO()):
            for case in cases:
                with self.subTest(case=case), self.assertRaises(SystemExit):
                    self.invoke("remote", "web", *case)
            ssh.assert_not_called()

    def test_fleet_scope(self):
        remote.add("web", "web-a", "production")
        remote.add("test", "web-b", "staging")
        with patch.object(remote.fleet, "run", return_value=0) as run:
            for args in (["versions", "--server", "web"], ["drift", "--group", "production"],
                         ["update", "--group", "production", "--dry-run"]):
                with self.assertRaises(SystemExit) as result:
                    self.invoke(*args)
                self.assertEqual(result.exception.code, 0)
                self.assertEqual(list(run.call_args.args[0]), ["web"])
            self.assertTrue(run.call_args.args[2])
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                self.invoke("update")
            self.assertEqual(run.call_count, 3)

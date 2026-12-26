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

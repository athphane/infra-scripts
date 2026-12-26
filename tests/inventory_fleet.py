"""Use disposable local Git repositories in place of remote dashboard checkouts."""

import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import fleet


class CheckoutTests(unittest.TestCase):
    def git(self, *args, repo=None):
        return subprocess.check_output(
            ["git", "-c", "user.name=Admin", "-c", "user.email=admin@example.com",
             "-c", "commit.gpgsign=false", *args],
            cwd=repo or self.origin, text=True,
        ).strip()

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.origin = root / "origin"
        self.server = root / "server"
        self.origin.mkdir()
        self.git("init", "-q", "-b", "main")
        script = self.origin / "scripts/infra.sh"
        script.parent.mkdir()
        script.write_text("#!/bin/bash\n")
        script.chmod(0o755)
        self.git("add", ".")
        self.git("commit", "-qm", "Initial")
        self.before = self.git("rev-parse", "HEAD")
        self.git("clone", "-q", str(self.origin), str(self.server))
        self.git("commit", "--allow-empty", "-qm", "Update")
        self.after = self.git("rev-parse", "HEAD")
        shortcut = root / "infra"
        shortcut.symlink_to(self.server / "scripts/infra.sh")
        self.script = fleet.CHECKOUT.replace("/usr/local/bin/infra", str(shortcut))

    def invoke(self, *args):
        return subprocess.run(
            ["bash", "-c", self.script, "infra", *args], text=True, capture_output=True,
        )

    def test_verified_fast_forward(self):
        preview = self.invoke()
        self.assertEqual(preview.stdout.split(), [self.before, self.after], preview.stderr)
        result = self.invoke(self.before, self.after)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), self.after)
        self.assertEqual(self.git("rev-parse", "HEAD", repo=self.server), self.after)

    def test_dirty_checkout_and_changed_target(self):
        extra = self.server / "untracked"
        extra.touch()
        self.assertNotEqual(self.invoke().returncode, 0)
        extra.unlink()
        self.git("commit", "--allow-empty", "-qm", "Another commit")
        result = self.invoke(self.before, self.after)
        self.assertIn("Origin changed", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD", repo=self.server), self.before)

    def test_divergent_history(self):
        self.git("commit", "--allow-empty", "-qm", "Local change", repo=self.server)
        local = self.git("rev-parse", "HEAD", repo=self.server)
        result = self.invoke(local, self.after)
        self.assertIn("not a fast-forward", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD", repo=self.server), local)


class FleetTests(unittest.TestCase):
    servers = {"first": {"ssh": "web-a"}, "second": {"ssh": "web-b"}}

    def test_drift_preserves_partial_results(self):
        def monitor(host):
            message = "No baseline saved." if host == "web-a" else "Changed  example.conf"
            return "MYSQL BACKUPS\nCONFIGURATION\n" + message, True

        with patch.object(fleet.monitor, "remote", side_effect=monitor):
            output, _, complete = fleet.preview(self.servers, configuration=True)
        self.assertFalse(complete)
        self.assertIn("Changed  example.conf", output)
        self.assertNotIn("MYSQL BACKUPS", output)

    def test_preview_cancel_and_stop_on_failure(self):
        with contextlib.redirect_stdout(io.StringIO()), \
                patch.object(sys.stdin, "isatty", return_value=True), \
                patch.object(sys.stdout, "isatty", return_value=True), \
                patch.object(fleet.shutil, "which", return_value="gum"), \
                patch.object(fleet, "choose", return_value="Cancel") as choose, \
                patch.object(fleet, "checkout", return_value=("a" * 40 + " " + "b" * 40, True)) as checkout:
            self.assertEqual(fleet.run(self.servers, "update", dry_run=True), 0)
            choose.assert_not_called()
            self.assertEqual(fleet.run(self.servers, "update"), 130)
            self.assertEqual(checkout.call_count, 4)
            choose.return_value = "Update dashboards"
            checkout.side_effect = lambda host, *args: ("failed", False) if args else checkout.return_value
            self.assertEqual(fleet.run(self.servers, "update"), 1)
            self.assertEqual(checkout.call_count, 7)
            checkout.assert_called_with("web-a", "a" * 40, "b" * 40)

    def test_invalid_response_blocks_updates(self):
        with patch.object(fleet, "checkout", return_value=("invalid", True)), \
                patch.object(fleet, "choose") as choose, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(fleet.run(self.servers, "update"), 1)
            choose.assert_not_called()

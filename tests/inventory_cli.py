"""Exercise the dashboard and CLI without root or an Ubuntu installation."""

import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import infra


class InventoryCLI(unittest.TestCase):
    def setUp(self):
        site = infra.sites.parse_site(Path("/"), "example.com", """
            server_name example.com www.example.com;
            proxy_pass http://127.0.0.1:8000;
        """)
        site.update(backend="unknown", workers=[], workers_error="", scheduler="—")
        self.data = {"sites": [site], "resources": infra.system.resources(), "services": None}

    def invoke(self, *args):
        output = io.StringIO()
        with patch.object(infra.os, "geteuid", return_value=0), \
                patch.object(infra, "inventory", return_value=self.data), \
                patch.object(sys, "argv", ["infra", *args]), \
                contextlib.redirect_stdout(output):
            infra.main()
        return output.getvalue()

    def test_reports(self):
        report = json.loads(self.invoke("inventory", "--json"))
        self.assertEqual(report["sites"][0]["domain"], "example.com")
        self.assertIn("Service status unavailable", self.invoke("inventory"))
        self.assertIn("127.0.0.1:8000", self.invoke("site", "www.example.com"))
        self.assertIn("WORKERS", self.invoke("sites"))
        self.assertIn("Workers", self.invoke("workers"))
        self.assertIn("example.com", self.invoke("schedules"))

    def test_narrow_menu(self):
        header, rows = infra.site_rows(self.data["sites"], columns=30)
        self.assertEqual(header, "SITE")
        self.assertEqual(rows, ["example.com"])

    def test_navigation(self):
        row = infra.site_rows(self.data["sites"], infra.shutil.get_terminal_size().columns)[1][0]
        choices = [row, "Nginx error log", "Back", "Refresh", "Quit"]
        with patch.object(infra, "inventory", return_value=self.data) as inventory, \
                patch.object(infra, "choose", side_effect=choices), \
                patch.object(infra.logs, "snapshot", return_value="log") as snapshot, \
                patch.object(infra, "page") as page:
            infra.dashboard()
        self.assertEqual(inventory.call_count, 3)
        snapshot.assert_called_once_with(self.data["sites"][0], "error")
        page.assert_called_once_with("log")

    def test_worker_log_selection(self):
        program = "infra-laravel-app-default"
        stopped = f"{program}_00  STOPPED"
        group = {"program": program, "processes": [stopped, f"{program}_01  RUNNING"]}
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / f"{program}-{suffix}.log" for suffix in ("00", "01", "other")]
            for path in paths:
                path.write_text(path.stem)

            with patch.object(Path, "glob", return_value=paths):
                files = infra.logs.worker_files(program)
            self.assertEqual(list(files), [f"{program}_00", f"{program}_01"])

            with patch.object(infra.logs, "worker_files", return_value=files), \
                    patch.object(infra, "choose", return_value=stopped) as choose, \
                    patch.object(infra, "page") as page:
                infra.worker_log(group)
            self.assertIn(stopped, choose.call_args.args[1])
            self.assertIn(str(paths[0]), page.call_args.args[0])

    def test_log_limits(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "app.log"
            path.write_text("old\n" + "next\n" * 199 + "last\x1b[2J\n")
            output = infra.clean(infra.logs.read_tail(directory, "*.log"))
            self.assertNotIn("old\n", output)
            self.assertNotIn("\x1b", output)
            self.assertIn("last", output)
            (path.parent / "link").symlink_to(path)
            with self.assertRaises(OSError):
                infra.logs.read_tail(directory, "link")

    def test_backend_listeners(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            net = root / "proc/net"
            net.mkdir(parents=True)
            (net / "tcp").write_text("0: 0100007F:1F40 00000000:0000 0A")
            (net / "unix").write_text("1: 2 0 00010000 0001 01 42 /run/php/infra-app.sock")
            sites = self.data["sites"] + [
                {"type": "php", "user": "app"},
                {"type": "php", "user": "other"},
            ]
            infra.system.attach_backends(sites, root)
            self.assertEqual([site["backend"] for site in sites], ["listening", "listening", "unseen"])

    def test_service_states(self):
        units = "nginx.service loaded failed failed nginx\ncron.service loaded active running cron"
        with patch.object(infra.system.subprocess, "check_output", return_value=units):
            self.assertEqual(infra.system.services(), {"nginx": "failed", "cron": "active"})


if __name__ == "__main__":
    unittest.main()

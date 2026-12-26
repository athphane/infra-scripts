"""Offline checks for operation selection, confirmation and privilege separation."""

from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import management as menu


class ManagementTest(unittest.TestCase):
    def setUp(self):
        self.site = {
            "domain": "example.com", "aliases": ["www.example.com"],
            "exposure": "direct", "user": "app", "path": "/srv/www/example.com",
            "laravel": True, "php": "8.3", "workers": [],
        }

    def test_cancel_is_default(self):
        for answer in ("Cancel", None):
            with patch.object(menu, "choose", return_value=answer) as choose, \
                    patch.object(menu, "execute") as run:
                self.assertFalse(menu.manage(None, "Server diagnostics"))
                self.assertEqual(choose.call_args.args[1][0], "Cancel")
                run.assert_not_called()

    def test_cancel_mid_form(self):
        with patch.object(menu, "ask", return_value="example.com"), \
                patch.object(menu, "choose", return_value=None), \
                patch.object(menu, "execute") as run:
            self.assertFalse(menu.manage(None, "Create site"))
            run.assert_not_called()

    def test_confirm_and_refresh(self):
        answers = ["Configure scheduler", "Confirm and run", "Return to dashboard"]
        with patch.object(menu, "choose", side_effect=answers) as choose, \
                patch.object(menu, "stream", return_value=1) as stream, patch("builtins.print"):
            self.assertTrue(menu.manage(self.site))
            stream.assert_called_once_with([
                str(menu.SCRIPTS / "laravel-scheduler.sh"), "app", "/srv/www/example.com", "8.3",
            ])
            self.assertIn("exit 1", choose.call_args.args[0])

    def test_create_proxy(self):
        with patch.object(menu, "select", side_effect=["proxy", "tunnel"]), \
                patch.object(menu, "ask", side_effect=["example.com", "app", "8081", "www.example.com"]):
            self.assertEqual(menu.create_site().command, [
                "site.sh", "example.com", "app", "proxy", "tunnel", "http://127.0.0.1:8081",
                "--alias", "www.example.com",
            ])

    def test_https_includes_aliases_and_requires_direct(self):
        with patch.object(menu, "ask", return_value="admin@example.com"):
            operation = menu.prepare("Configure HTTPS", self.site)
            self.assertEqual(operation.command, [
                "https.sh", "example.com", "admin@example.com", "www.example.com",
            ])
            self.site["exposure"] = "tunnel"
            with self.assertRaises(ValueError):
                menu.prepare("Configure HTTPS", self.site)

    def test_no_php_version(self):
        self.site["php"] = ""
        self.assertEqual(menu.actions(self.site), ["Configure HTTPS"])

    def test_worker_group_scope(self):
        self.site["workers"] = [{"name": "default", "program": "infra-laravel-app-default"}]
        for action in ("start", "stop", "restart"):
            with patch.object(menu, "select", side_effect=["default", action]):
                self.assertEqual(menu.control_workers(self.site).command, [
                    "supervisorctl", "-c", menu.SUPERVISOR, action, "infra-laravel-app-default:*",
                ])
        with patch.object(menu, "ask", return_value="default"):
            with self.assertRaises(ValueError):
                menu.add_worker(self.site)

    def test_deployment_choices(self):
        with patch.object(menu, "ask", return_value="main"), \
                patch.object(menu, "select", side_effect=["Run migrations", "Terminate Horizon"]):
            operation = menu.deployment(self.site)
        self.assertEqual(operation.owner, "app")
        self.assertEqual(operation.command, [
            "deploy-laravel.sh", "/srv/www/example.com", "main", "8.3",
            "--migrate", "--horizon-terminate",
        ])

    def test_deploy_identity_and_cleanup(self):
        account = SimpleNamespace(pw_uid=1234, pw_gid=1235, pw_dir="/home/app", pw_name="app")
        operation = menu.Operation(["deploy-laravel.sh", "/srv/www/example.com", "main", "8.3"], "", "app")
        folder = tempfile.TemporaryDirectory()
        with patch.object(menu.pwd, "getpwnam", return_value=account), \
                patch.object(menu.tempfile, "TemporaryDirectory", return_value=folder), \
                patch.object(menu, "stream", return_value=0) as stream:
            menu.execute(operation)
            identity = stream.call_args.kwargs
            self.assertEqual(identity["user"], 1234)
            self.assertEqual(identity["group"], 1235)
            self.assertEqual(identity["extra_groups"], [])
            self.assertEqual(identity["env"]["HOME"], "/home/app")
            self.assertNotIn("SSH_AUTH_SOCK", identity["env"])
            self.assertFalse(Path(folder.name).exists())
            account.pw_uid = 0
            with self.assertRaises(ValueError):
                menu.execute(operation)

    def test_reject_option_injection(self):
        with patch.object(menu.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "--alias")):
            with self.assertRaises(ValueError):
                menu.ask("Username")


    def test_direct_worker_confirmation_and_status(self):
        self.site["workers"] = [{"name": "mail", "program": "infra-laravel-app-mail"}]
        args = SimpleNamespace(operation="worker-stop", domain="www.example.com", worker_group="mail")
        with patch.object(menu, "choose", return_value="Confirm and run") as choose, \
                patch.object(menu, "execute", return_value=7) as execute, patch("builtins.print"):
            self.assertEqual(menu.direct(args, [self.site]), 7)
        self.assertIn("example.com", choose.call_args.args[0])
        self.assertEqual(choose.call_args.args[1][0], "Cancel")
        self.assertEqual(execute.call_args.args[0].command[-2:], ["stop", "infra-laravel-app-mail:*"])

    def test_direct_refuses_missing_or_ambiguous_target(self):
        args = SimpleNamespace(operation="worker-restart", domain="example.com", worker_group="mail")
        with patch.object(menu, "execute") as execute:
            for sites in ([], [self.site], [self.site, self.site]):
                with self.assertRaises(ValueError):
                    menu.direct(args, sites)
            execute.assert_not_called()

    def test_direct_deploy_cancelled(self):
        args = SimpleNamespace(operation="deploy", domain="example.com", worker_group=None)
        with patch.object(menu, "ask", return_value="main"), \
                patch.object(menu, "choose", side_effect=["Skip", "No restart", "Cancel"]), \
                patch.object(menu, "execute") as execute:
            with self.assertRaises(menu.Cancelled):
                menu.direct(args, [self.site])
            execute.assert_not_called()

    def test_database_creation(self):
        with patch.object(menu, "ask", side_effect=["app", "bad-name"]):
            self.assertEqual(menu.prepare("Create MySQL database", None).command, ["database.sh", "app"])
            with self.assertRaises(ValueError):
                menu.prepare("Create MySQL database", None)


if __name__ == "__main__":
    unittest.main()

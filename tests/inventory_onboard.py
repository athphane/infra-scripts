"""Exercise onboarding without opening network connections or invoking sudo."""

import argparse
import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
import onboard
import remote


class OnboardingTests(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        stack.enter_context(patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root)))
        stack.enter_context(patch.object(os, "geteuid", return_value=1000))
        stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        stack.enter_context(patch.object(sys.stdin, "isatty", return_value=True))
        stack.enter_context(patch.object(sys.stdout, "isatty", return_value=True))
        stack.enter_context(patch.object(onboard.shutil, "which", return_value="gum"))
        self.choose = stack.enter_context(patch.object(onboard, "choose", return_value="Continue"))
        self.stage = stack.enter_context(patch.object(onboard, "stage"))
        self.git = stack.enter_context(patch.object(onboard, "git", side_effect=self.git_output))
        parser = argparse.ArgumentParser()
        remote.register(parser.add_subparsers(dest="command"))
        self.args = parser.parse_args([
            "provision", "web", "root@web-a", "example-org", "admin", "--group", "production",
        ])

    def git_output(self, *args):
        if args[0] == "remote":
            return "git@github.com:example-org/infra-scripts.git"
        if args[0] == "ls-remote":
            return "a" * 40 + " refs/heads/main"
        if args[:2] == ("bundle", "list-heads"):
            return "a" * 40 + " " + onboard.REF
        return "a" * 40

    def test_register_only_admin(self):
        self.args.web = True
        remote.run(self.args)
        initial, dashboard = self.stage.call_args_list
        self.assertEqual(initial.args[0], "root@web-a")
        self.assertEqual(initial.args[-1], ["example-org", "admin", "--web"])
        self.assertEqual(dashboard.args[0], "admin@web-a")
        self.assertEqual(remote.load(), {"web": {"ssh": "admin@web-a", "group": "production"}})
        with self.assertRaises(ValueError):
            remote.run(self.args)
        self.assertEqual(self.stage.call_count, 2)

    def test_dry_run_and_cancel(self):
        self.args.dry_run = True
        remote.run(self.args)
        self.choose.assert_not_called()
        self.args.dry_run = False
        self.choose.return_value = "Cancel"
        with self.assertRaises(SystemExit):
            remote.run(self.args)
        self.assertFalse(any(call.args[0] == "ls-remote" for call in self.git.call_args_list))
        self.stage.assert_not_called()
        self.assertEqual(remote.load(), {})

    def test_finish_and_failure(self):
        self.args.finish = True
        self.stage.side_effect = ValueError("failed")
        with self.assertRaises(ValueError):
            remote.run(self.args)
        self.assertEqual(self.stage.call_count, 1)
        self.assertEqual(self.stage.call_args.args[-2], "dashboard")
        self.assertEqual(remote.load(), {})

    def test_changed_origin_and_invalid_login(self):
        self.git.side_effect = lambda *args: "changed" if args[0] == "ls-remote" else self.git_output(*args)
        with self.assertRaises(ValueError):
            remote.run(self.args)
        for login in ("root", "-invalid", "admin;other"):
            self.args.login = login
            with self.assertRaises(ValueError):
                remote.run(self.args)
        self.stage.assert_not_called()


class BundleTests(unittest.TestCase):
    def test_private_upload_and_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env = dict(os.environ, HOME=directory)
            repo = root / "source"
            subprocess.run(["git", "init", "-q", "-b", "main", repo], check=True)

            def git(*args):
                return subprocess.check_output(
                    ["git", "-c", "user.name=Admin", "-c", "user.email=admin@example.com",
                     "-c", "commit.gpgsign=false", *args], cwd=repo, text=True,
                ).strip()

            git("commit", "--allow-empty", "-qm", "Initial")
            git("update-ref", onboard.REF, "HEAD")
            bundle = root / "source.bundle"
            git("bundle", "create", str(bundle), onboard.REF)
            with bundle.open("rb") as stream:
                name = subprocess.check_output(
                    ["bash", "-c", onboard.UPLOAD], env=env, stdin=stream, text=True,
                ).strip()
            self.assertEqual((root / name).stat().st_mode & 0o777, 0o700)
            self.assertEqual((root / name / "main.bundle").read_bytes(), bundle.read_bytes())

            # Exercise the checkout itself with no OS provisioning or installer.
            env.update(
                dir=str(root / name),
                checkout=str(root / name / "repo"),
                revision=git("rev-parse", "HEAD"),
                origin="git@github.com:example-org/infra-scripts.git",
            )
            result = subprocess.check_output(
                ["bash", "-ec", onboard.CHECKOUT + "git rev-parse HEAD"], env=env, text=True,
            )
            self.assertEqual(result.strip(), env["revision"])
            self.assertEqual(git("-C", str(root / name / "repo"), "status", "--porcelain"), "")

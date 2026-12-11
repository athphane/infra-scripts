"""Send a signed deployment event. Called only by deploy-laravel.sh."""

import hashlib
import hmac
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
from datetime import datetime, timezone
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    """A signed event belongs only to the configured recipient."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def timestamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat(timespec="seconds")


def git(checkout, *args):
    try:
        result = subprocess.run(
            ["git", "-C", checkout, *args], capture_output=True, timeout=1,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None

    if result.returncode == 0:
        return result.stdout.decode(errors="replace").rstrip("\n")


def git_state(checkout, locked, previous, target):
    state = {
        "before_sha": previous or None,
        "target_sha": target or None,
        "checkout_sha": None,
        "incoming_commits": None,
        "commit": None,
    }
    if not locked:
        return state

    state["checkout_sha"] = git(checkout, "rev-parse", "--verify", "HEAD")
    if previous and target:
        count = git(checkout, "rev-list", "--count", f"{previous}..{target}")
        if count and count.isdigit():
            state["incoming_commits"] = int(count)

    revision = target or state["checkout_sha"]
    if revision:
        details = git(checkout, "show", "-s", "--no-show-signature",
                      "--format=%an%x00%aI%x00%cI%x00%s", revision)
        if details:
            author, authored, committed, subject = details.split("\x00", 3)
            state["commit"] = {
                "sha": revision,
                "author": author,
                "authored_at": authored,
                "committed_at": committed,
                "subject": subject,
            }
    return state


def main():
    (config_path, deployment_id, status, exit_code, checkout, branch, php,
     migrate, worker, reason, previous, target, locked, *steps) = sys.argv[1:]
    config = json.loads(Path(config_path).read_text())
    endpoint = urlsplit(config["url"])
    secret = config["secret"]
    if endpoint.scheme != "https" or not endpoint.hostname or endpoint.username is not None:
        raise ValueError("invalid HTTPS endpoint")
    if not isinstance(secret, str) or not secret:
        raise ValueError("missing signing secret")

    now = int(time.time())
    timeline = []
    for step in steps:
        name, epoch = step.split(":")
        timeline.append({"stage": name, "started_at": timestamp(int(epoch))})

    ci_keys = ("repository", "workflow", "run_id", "run_number", "run_attempt",
               "actor", "event_name", "sha", "ref", "server_url")
    ci = {}
    for key in ci_keys:
        value = os.environ.get(f"GITHUB_{key.upper()}")
        if value:
            ci[key] = value
    if ci.get("repository") and ci.get("run_id") and ci.get("server_url"):
        ci["run_url"] = f"{ci['server_url']}/{ci['repository']}/actions/runs/{ci['run_id']}"

    context = config.get("context", {})
    extra = json.loads(os.environ.get("DEPLOY_REPORT_CONTEXT_JSON") or "{}")
    if not isinstance(context, dict) or not isinstance(extra, dict):
        raise ValueError("context must be a JSON object")
    context.update(extra)

    app = config.get("app") or Path(checkout).name
    started = int(steps[0].split(":")[1])
    event = {
        "schema_version": 1,
        "id": f"{deployment_id}.{status}",
        "correlation_id": deployment_id,
        "source": "infra-scripts/deploy-laravel",
        "type": f"deployment.{status}",
        "subject": app,
        "time": timestamp(now),
        "context": context,
        "data": {
            "app": app,
            "environment": config.get("environment"),
            "host": socket.gethostname(),
            "checkout": checkout,
            "branch": branch,
            "php_version": php,
            "options": {"migrate": migrate == "true", "worker_restart": worker.lstrip("-") or None},
            "status": status,
            "started_at": timestamp(started),
            "finished_at": timestamp(now) if exit_code else None,
            "duration_seconds": max(0, now - started) if exit_code else None,
            "stage": timeline[-1]["stage"],
            "timeline": timeline,
            "exit_code": int(exit_code) if exit_code else None,
            "error": reason or None,
            "git": git_state(checkout, locked == "true", previous, target),
            "github": ci or None,
        },
    }

    body = json.dumps(event, separators=(",", ":")).encode()
    signature = hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
    request = Request(config["url"], data=body, headers={
        "Content-Type": "application/json",
        "User-Agent": "infra-scripts-deploy-reporter/1.0",
        "X-Hub-Signature-256": "sha256=" + signature,
    })
    with build_opener(NoRedirect).open(request, timeout=3) as response:
        if not 200 <= response.status < 300:
            raise ValueError("unexpected response status")


if __name__ == "__main__":
    try:
        main()
    except HTTPError as exc:
        sys.exit(f"Deployment webhook returned HTTP {exc.code}.")
    except Exception as exc:
        # Exception messages can include the endpoint or raw configuration.
        sys.exit(f"Deployment webhook error ({type(exc).__name__}).")

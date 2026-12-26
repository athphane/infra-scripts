"""Build and confirm a single operation before invoking the existing server tools."""

from dataclasses import dataclass
from pathlib import Path
import pwd
import re
import shlex
import shutil
import socket
import subprocess
import tempfile

from infra_ui import choose, clean, page
from inventory.sites import valid_domain


SCRIPTS = Path(__file__).resolve().parents[1]
SUPERVISOR = "/etc/supervisor/supervisord.conf"


@dataclass
class Operation:
    command: list[str]
    warning: str
    owner: str = ""


class Cancelled(Exception):
    pass


def select(label, options):
    value = choose(label, [*options, "Cancel"])
    if value in (None, "Cancel"):
        raise Cancelled
    return value


def ask(label, default="", *, optional=False):
    result = subprocess.run(
        ["gum", "input", "--header", label, "--value", default, "--placeholder", ""],
        stdout=subprocess.PIPE, text=True,
    )
    if result.returncode:
        raise Cancelled

    value = result.stdout.strip()
    if not value and not optional:
        raise Cancelled
    if not value.isprintable() or value.startswith("-"):
        raise ValueError("Use printable values that do not begin with a dash.")
    return value


def aliases():
    names = ask("Aliases, comma separated (optional)", optional=True)
    arguments = []
    for name in names.split(",") if names else []:
        name = name.strip()
        if not valid_domain(name):
            raise ValueError("Enter valid lowercase hostnames for aliases.")
        arguments.extend(["--alias", name])
    return arguments


def create_site():
    domain = ask("Primary domain")
    if not valid_domain(domain):
        raise ValueError("Enter a valid lowercase hostname.")
    kind = select("Site type", ["php", "static", "proxy"])
    user = ask("Site label" if kind == "proxy" else "New Linux username")
    exposure = select("Exposure", ["direct", "tunnel"])
    command = ["site.sh", domain, user, kind, exposure]
    if kind == "php":
        command.append(ask("Installed PHP version (major.minor)"))
    elif kind == "proxy":
        port = ask("Local HTTP upstream port")
        if not re.fullmatch("[0-9]{1,5}", port) or not 1 <= int(port) <= 65535:
            raise ValueError("Use a port between 1 and 65535.")
        command.append("http://127.0.0.1:" + port)
    command.extend(aliases())

    warning = "Enable the nginx site and reload nginx."
    if kind != "proxy":
        warning += " Create a user and empty site directory."
    return Operation(command, warning)


def add_worker(site):
    name = ask("New worker group name", "default")
    if not re.fullmatch("[a-z][a-z0-9_]{0,30}", name):
        raise ValueError("Use a lowercase group name with letters, digits or underscores.")
    config = Path(SUPERVISOR).parent / "conf.d" / f"infra-laravel-{site['user']}-{name}.conf"
    known = any(group["name"] == name for group in site["workers"])
    if config.exists() or config.is_symlink() or known:
        raise ValueError("That group already exists. Use laravel-worker.sh to reconfigure it.")
    connection = ask("Laravel queue connection")
    queues = ask("Queue names in priority order, comma separated (optional)", optional=True)
    count = ask("Number of processes", "1")
    command = [
        "laravel-worker.sh", site["user"], site["path"], site["php"], connection,
        "--name", name, "--processes", count,
    ]
    if queues:
        command.extend(["--queue", queues])
    visibility = ask("SQS visibility timeout in seconds (leave blank for other drivers)", optional=True)
    if visibility:
        command.extend(["--visibility-timeout", visibility])
    return Operation(command, "Start processing real jobs using the worker script's default tuning.")


def control_workers(site, name=None, action=None):
    groups = {group["name"]: group["program"] for group in site["workers"]}
    if name is None:
        name = select("Managed worker group", list(groups))
    if name not in groups:
        raise ValueError("Unknown managed worker group for this site.")
    if action is None:
        action = select("Supervisor action", ["start", "stop", "restart"])
    return Operation(
        ["supervisorctl", "-c", SUPERVISOR, action, groups[name] + ":*"],
        f"{action.capitalize()} all processes in this group. Supervisor may wait for active jobs.",
    )


def deployment(site):
    branch = ask("Existing deployment branch")
    command = ["deploy-laravel.sh", site["path"], branch, site["php"]]
    if select("Database migrations", ["Skip", "Run migrations"]) == "Run migrations":
        command.append("--migrate")
    restart = select("After deployment", ["No restart", "Restart queues", "Terminate Horizon"])
    if restart == "Restart queues":
        command.append("--queue-restart")
    elif restart == "Terminate Horizon":
        command.append("--horizon-terminate")
    return Operation(
        command,
        "Update the live checkout from origin, install dependencies and build assets. "
        "No automatic rollback. Configured deployment webhooks will run.",
        owner=site["user"],
    )


def actions(site):
    options = []
    if site["exposure"] == "direct":
        options.append("Configure HTTPS")
    if site["workers"]:
        options.append("Control worker group")
    if site["laravel"] and site["php"] and site["user"] and site["user"] != "root":
        options.extend(["Add worker group", "Configure scheduler", "Deploy Laravel"])
    return options


def prepare(action, site):
    if action == "Create site":
        return create_site()
    if action == "Create MySQL database":
        name = ask("New MySQL database name")
        if not re.fullmatch("[a-z][a-z0-9_]{0,26}", name):
            raise ValueError("Use up to 27 lowercase letters, digits or underscores, starting with a letter.")
        return Operation(
            ["database.sh", name],
            f"Create {name} and local {name}_user accounts. Save credentials in /root/database-{name}.txt. "
            "No automatic rollback.",
        )
    if action == "Server diagnostics":
        return Operation(["doctor.sh"], "Check server health and record the diagnostic run.")
    if action not in actions(site):
        raise ValueError("Action unavailable for this site.")
    if action == "Configure HTTPS":
        email = ask("Certificate contact email")
        if not re.fullmatch(r"[^@\s]+@[^@\s]+", email):
            raise ValueError("Enter a certificate contact email.")
        return Operation(
            ["https.sh", site["domain"], email, *site["aliases"]],
            "Accept the CA terms, request a certificate for all configured names, "
            "enable HTTPS redirects and automatic renewal.",
        )
    if action == "Control worker group":
        return control_workers(site)
    if action == "Add worker group":
        return add_worker(site)
    if action == "Configure scheduler":
        return Operation(
            ["laravel-scheduler.sh", site["user"], site["path"], site["php"]],
            "Install or update the user's managed cron entry. Run every minute and journal scheduler exit codes.",
        )
    if action == "Deploy Laravel":
        return deployment(site)
    raise ValueError("Unknown operation.")


def stream(command, **identity):
    with subprocess.Popen(
        command, cwd="/", stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, errors="replace", **identity,
    ) as process:
        for line in process.stdout:
            print(clean(line), end="", flush=True)
        return process.wait()


def deploy(operation):
    account = pwd.getpwnam(operation.owner)
    if not account.pw_uid or not account.pw_gid:
        raise ValueError("Deployment requires an unprivileged site account.")

    # The site user cannot traverse an administrator's private checkout.
    # Expose only these two trusted files for the duration of this deployment.
    with tempfile.TemporaryDirectory(prefix="infra-deploy-", dir="/run") as directory:
        root = Path(directory)
        (root / "lib").mkdir()
        for name in ("deploy-laravel.sh", "lib/deploy-report.py"):
            shutil.copyfile(SCRIPTS / name, root / name)
            (root / name).chmod(0o644)
        (root / "lib").chmod(0o755)
        root.chmod(0o755)

        return stream(
            ["/bin/bash", str(root / "deploy-laravel.sh"), *operation.command[1:]],
            user=account.pw_uid, group=account.pw_gid, extra_groups=[],
            env={
                "HOME": account.pw_dir,
                "USER": account.pw_name,
                "LOGNAME": account.pw_name,
                "PATH": "/usr/local/bin:/usr/bin:/bin",
                "LANG": "C.UTF-8",
            },
        )


def execute(operation):
    command, *args = operation.command
    if command == "deploy-laravel.sh":
        return deploy(operation)
    if command == "supervisorctl":
        return stream(["/usr/bin/supervisorctl", *args])
    return stream([str(SCRIPTS / command), *args])


def confirm_and_run(site, action, operation):
    target = site["domain"] if site else "Server"
    preview = (
        f"{socket.gethostname()} · {target} · {action} · as {operation.owner or 'root'}\n"
        f"{operation.warning}\n\n{shlex.join(operation.command)}"
    )
    if choose(preview, ["Cancel", "Confirm and run"]) != "Confirm and run":
        raise Cancelled

    print(clean(preview), flush=True)
    return execute(operation)


def manage(site, action=None):
    """Return to the dashboard after execution to refresh the inventory."""
    try:
        if site:
            action = select(site["domain"], actions(site))
        operation = prepare(action, site)
        code = confirm_and_run(site, action, operation)
        if action == "Server diagnostics" and code == 1:
            message = "Diagnostics reported failures. Review the output above."
        elif action == "Server diagnostics" and code == 2:
            message = "Diagnostics completed with warnings."
        elif code:
            message = f"{action} failed (exit {code}). Review the output for partial changes."
        else:
            message = f"{action} completed."
        choose(message, ["Return to dashboard"])
        return True
    except Cancelled:
        return False
    except (KeyError, OSError, ValueError) as error:
        page(f"Cannot complete this action. {error}")
        return True


SERVER_ACTIONS = {
    "create-site": "Create site",
    "create-database": "Create MySQL database",
    "doctor": "Server diagnostics",
}
SITE_ACTIONS = {
    "deploy": "Deploy Laravel",
    "https": "Configure HTTPS",
    "scheduler": "Configure scheduler",
    "worker-add": "Add worker group",
}
WORKER_ACTIONS = {"worker-start": "start", "worker-stop": "stop", "worker-restart": "restart"}


def arguments(parser, *, required):
    parser.add_argument(
        "operation", nargs=None if required else "?",
        choices=[*SERVER_ACTIONS, *SITE_ACTIONS, *WORKER_ACTIONS],
    )
    parser.add_argument("domain", nargs="?", help="Primary domain or alias for site actions")
    parser.add_argument("worker_group", nargs="?", help="Managed group for worker start, stop or restart")


def command_args(args):
    """Validate the same restricted command syntax on both sides of SSH."""
    if not args.operation:
        return []
    if args.operation in SERVER_ACTIONS:
        if args.domain is not None:
            raise ValueError("Server actions take no domain.")
        return [args.operation]
    if not args.domain or not valid_domain(args.domain):
        raise ValueError("Provide a lowercase site domain or alias.")
    if args.operation in WORKER_ACTIONS:
        if not re.fullmatch("[a-z][a-z0-9_]{0,30}", args.worker_group or ""):
            raise ValueError("Provide a valid managed worker group name.")
        return [args.operation, args.domain, args.worker_group]
    if args.worker_group is not None:
        raise ValueError("Unexpected worker group.")
    return [args.operation, args.domain]


def direct(args, sites):
    command_args(args)
    site = None
    if args.operation in SERVER_ACTIONS:
        action = SERVER_ACTIONS[args.operation]
    else:
        matches = [
            item for item in sites
            if args.domain in [item["domain"], *item["aliases"]]
        ]
        if len(matches) != 1:
            raise ValueError("Expected exactly one enabled site for this domain or alias.")
        site = matches[0]
        if args.operation in WORKER_ACTIONS:
            verb = WORKER_ACTIONS[args.operation]
            operation = control_workers(site, args.worker_group, verb)
            return confirm_and_run(site, f"{verb.capitalize()} worker group", operation)
        action = SITE_ACTIONS[args.operation]

    return confirm_and_run(site, action, prepare(action, site))

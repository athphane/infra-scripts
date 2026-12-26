"""Workstation server registry and SSH dashboard launcher."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

import fleet
import management
import onboard
from infra_ui import choose, clean, page, site_rows
from inventory import monitor


FLEET_COMMANDS = {
    "versions": "Compare installed dashboard commits with each origin/main",
    "drift": "Compare configuration with each server's saved baseline",
    "update": "Preview and confirm dashboard fast-forwards",
}
WORKSTATION_COMMANDS = {"servers", "remote", "overview", "find", "provision", *FLEET_COMMANDS}


def registry_path():
    config = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    return Path(config) / "infra" / "servers.json"


def validate(name, host, group):
    for label in (name, group):
        if not isinstance(label, str) or not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}", label):
            raise ValueError("Use a simple server name and group (up to 63 characters).")
    if not isinstance(host, str) or not monitor.valid_host(host):
        raise ValueError("Expected an SSH alias or user@host.")


def load():
    try:
        servers = json.loads(registry_path().read_text())
    except FileNotFoundError:
        return {}

    if not isinstance(servers, dict):
        raise ValueError("Expected a server registry object.")
    for name, entry in servers.items():
        if not isinstance(entry, dict) or set(entry) != {"ssh", "group"}:
            raise ValueError(f"Invalid registry entry for {name!r}")
        validate(name, entry["ssh"], entry["group"])
    return servers


def save(servers):
    path = registry_path()
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as pending:
        try:
            json.dump(servers, pending, indent=2, sort_keys=True)
            pending.write("\n")
            pending.close()
            os.replace(pending.name, path)
        finally:
            Path(pending.name).unlink(missing_ok=True)


def add(name, host, group):
    validate(name, host, group)
    servers = load()
    if name in servers:
        raise ValueError("Server already registered.")
    servers[name] = {"ssh": host, "group": group}
    save(servers)


def table(servers):
    widths = [max([12] + [len(name) for name in servers]),
              max([12] + [len(entry["group"]) for entry in servers.values()])]

    def row(name, group, host):
        return f"{name:<{widths[0]}}  {group:<{widths[1]}}  {host}"

    header = row("SERVER", "GROUP", "SSH DESTINATION")
    rows = [row(name, entry["group"], entry["ssh"]) for name, entry in servers.items()]
    return header, rows


def connect(host, operation=None):
    command = ["sudo", "/usr/local/bin/infra"]
    if operation:
        command.extend(["manage", *operation])
    return subprocess.run([
        "ssh", "-t", "-oStrictHostKeyChecking=yes", "--", host,
        shlex.join(command),
    ]).returncode


def snapshot(entry):
    return monitor.remote(entry["ssh"], inventory=True)


def worker_report(sites):
    lines = []
    for site in sites:
        if site["workers_error"]:
            lines.append(f'{site["domain"]}   {site["workers_error"]}')
        for group in site["workers"]:
            running = group["running"]
            expected = group["expected"]
            count = f"{running if running is not None else '?'}/{expected}"
            if running is not None and running != expected:
                count = "! " + count
            lines.append(
                f'{site["domain"]}   {group["name"]}   {count} running   '
                f'connection {group["connection"]}   queue {group["queue"]}'
            )
            lines.extend("    " + process for process in group["processes"])
    if not lines:
        return ["No managed worker groups"]
    return lines


def schedule_report(sites):
    lines = []
    for site in sites:
        if not site["laravel"]:
            continue
        history = {True: "enabled", False: "disabled", None: "unknown"}[site.get("history_enabled")]
        lines.append(f'{site["domain"]}   {site["scheduler"]}   history {history}')
    return lines or ["No Laravel sites"]


def service_report(services):
    if services is None:
        return ["Service status unavailable"]
    if not isinstance(services, dict):
        raise ValueError
    return [f"{unit}   {state}" for unit, state in services.items()] or ["No matching loaded services"]


def overview(servers, domain=None, *, view="sites"):
    blocks = []
    complete = True
    matches = 0
    with ThreadPoolExecutor(max_workers=5) as pool:
        results = list(pool.map(snapshot, servers.values()))

    for name, (output, success) in zip(servers, results):
        title = f"── {name} ──"
        if not success:
            blocks.append(f"{title}\n{output}")
            complete = False
            continue

        try:
            data = json.loads(output)
            if view == "services":
                blocks.append("\n".join([title, *service_report(data["services"])]))
                continue

            sites = data["sites"]
            if not isinstance(sites, list):
                raise ValueError
            if domain:
                sites = [
                    site for site in sites
                    if domain in [site["domain"], *site["aliases"]]
                ]
                if not sites:
                    continue
            if view == "workers":
                report = worker_report(sites)
            elif view == "schedules":
                report = schedule_report(sites)
            else:
                header, rows = site_rows(sites)
                report = [header, *rows] if rows else ["No enabled managed sites"]
        except (TypeError, KeyError, ValueError, RecursionError):
            blocks.append(f"{title}\nInvalid inventory from server.")
            complete = False
            continue

        matches += len(sites)
        blocks.append("\n".join([title, *report]))

    if not servers:
        return "No registered servers.", False
    if domain and not matches:
        blocks.append("No matching site in available reports.")
        complete = False
    return clean("\n\n".join(blocks)), complete


def picker():
    if not (sys.stdin.isatty() and sys.stdout.isatty() and shutil.which("gum")):
        raise ValueError("Interactive mode requires a terminal and Gum. Try 'infra servers'.")

    while True:
        servers = load()
        header, rows = table(servers)
        title = f"INFRA   /   Remote servers    ·    {len(rows)} registered"
        title += "\n\n  " + (header if rows else "Add a server using an existing SSH alias.")
        views = {
            "All sites": "sites",
            "All workers": "workers",
            "All schedules": "schedules",
            "All services": "services",
        }
        actions = []
        if rows:
            actions = [*views, "Fleet monitoring", "Script versions", "Configuration drift", "Update dashboards"]
        choice = choose(title, [*rows, *actions, "Add server", "Quit"])
        if choice in (None, "Quit"):
            return
        if choice == "Add server":
            try:
                name = input("Server name (blank to cancel): ").strip()
                if name:
                    host = input("SSH alias or user@host: ").strip()
                    group = input("Group [default]: ").strip() or "default"
                    add(name, host, group)
            except ValueError as error:
                page(str(error))
            except EOFError:
                return
        elif choice in views:
            page(overview(servers, view=views[choice])[0])
        elif choice in ("Script versions", "Configuration drift"):
            page(fleet.preview(servers, configuration=choice == "Configuration drift")[0])
        elif choice == "Update dashboards":
            groups = sorted({entry["group"] for entry in servers.values()})
            scope = choose("Preview dashboard updates", ["Cancel", "All servers", *["Group " + g for g in groups]])
            if scope in (None, "Cancel"):
                continue
            if scope != "All servers":
                group = scope.removeprefix("Group ")
                servers = {name: entry for name, entry in servers.items() if entry["group"] == group}
            fleet.run(servers, "update")
            choose("Dashboard update finished", ["Return to servers"])
        elif choice == "Fleet monitoring":
            page(monitor.fleet([entry["ssh"] for entry in servers.values()])[0])
        else:
            host = list(servers.values())[rows.index(choice)]["ssh"]
            status = connect(host)
            if status:
                page(f"{host} exited with status {status}.")


def register(commands):
    onboard.register(commands)
    for name, description in FLEET_COMMANDS.items():
        command = commands.add_parser(name, help=description)
        scope = command.add_mutually_exclusive_group(required=name == "update")
        scope.add_argument("--server", help="One registered server")
        scope.add_argument("--group", help="Registered server group")
        scope.add_argument("--all", action="store_true", help="All registered servers")
        if name == "update":
            command.add_argument("--dry-run", action="store_true", help="Preview without updating")

    for command, help_text in (
        ("overview", "List sites across registered servers"),
        ("find", "Locate a site by domain or alias"),
    ):
        report = commands.add_parser(command, help=help_text)
        report.add_argument("--group")
        if command == "find":
            report.add_argument("domain")

    servers = commands.add_parser("servers", help="List or edit the local server registry")
    actions = servers.add_subparsers(dest="action")
    create = actions.add_parser("add")
    create.add_argument("name")
    create.add_argument("host")
    create.add_argument("--group", default="default")
    remove = actions.add_parser("remove")
    remove.add_argument("name")
    remote = commands.add_parser("remote", help="Open a dashboard or confirm one remote action")
    remote.add_argument("name", nargs="?")
    management.arguments(remote, required=False)


def run(args):
    if os.geteuid() == 0:
        raise ValueError("Run workstation commands without sudo.")
    if not args.command or (args.command == "remote" and not args.name):
        return picker()
    if args.command == "servers" and args.action == "add":
        return add(args.name, args.host, args.group)

    servers = load()
    if args.command == "provision":
        validate(args.name, args.host, args.group)
        if args.name in servers:
            raise ValueError("Server already registered.")
        admin = onboard.run(args)
        if admin:
            add(args.name, admin, args.group)
            print(f"Registered {args.name}. Open it with infra remote {args.name}")
        return

    if args.command not in ("remote", "servers"):
        if args.group is not None:
            servers = {name: entry for name, entry in servers.items() if entry["group"] == args.group}
            if not servers:
                raise ValueError("Unknown group.")
        if args.command in FLEET_COMMANDS:
            if args.server is not None:
                if args.server not in servers:
                    raise ValueError("Unknown server.")
                servers = {args.server: servers[args.server]}
            sys.exit(fleet.run(servers, args.command, getattr(args, "dry_run", False)))
        view = "sites" if args.command in ("overview", "find") else args.command
        output, complete = overview(servers, getattr(args, "domain", None), view=view)
        print(output)
        if not complete:
            sys.exit(1)
        return

    if args.command == "servers" and not args.action:
        header, rows = table(servers)
        print("\n".join([header, *rows]) if rows else "No registered servers.")
        return
    if args.name not in servers:
        raise ValueError("Unknown server. Run 'infra servers' to list names.")
    if args.command == "remote":
        operation = management.command_args(args)
        host = servers[args.name]["ssh"]
        if operation:
            print(f"Target: {args.name} ({host})", flush=True)
        sys.exit(connect(host, operation))
    del servers[args.name]
    save(servers)

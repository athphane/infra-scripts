"""Server inventory and interactive management with Gum."""

import argparse
import json
import os
from pathlib import Path
import shutil
import sys
import textwrap

sys.path.insert(0, str(Path(__file__).resolve().parent))
import management
from infra_ui import choose, clean, page
from inventory import logs, monitor, schedules, sites, system, workers


def inventory():
    root = Path("/")
    found = sites.discover(root)
    system.attach_backends(found, root)
    workers.attach(found, root)
    schedules.attach(found, root)
    return {"resources": system.resources(), "services": system.services(), "sites": found}


def summary(data):
    stats = data["resources"]
    hours = stats["uptime_seconds"] // 3600
    lines = [
        f"INFRA   {os.uname().nodename}   up {hours // 24}d {hours % 24}h",
        f"CPU {stats['cpu_percent']:.0f}%   Load {stats['load'][0]:.2f}   "
        f"RAM {stats['memory_used']/2**30:.1f}/{stats['memory_total']/2**30:.1f} GiB   "
        f"Disk / {stats['disk_used']/2**30:.1f}/{stats['disk_total']/2**30:.1f} GiB",
    ]
    units = data["services"]
    if units is None:
        lines.append("Service status unavailable")
    elif not units:
        lines.append("No matching loaded services")
    else:
        labels = [f"● {name}" if state == "active" else f"○ {name} ({state})"
                  for name, state in units.items()]
        width = max(30, shutil.get_terminal_size().columns - 4)
        lines.extend(textwrap.wrap("   ".join(labels), width))
    return "\n".join(lines)


def counts(site):
    groups = site["workers"]
    if site["workers_error"] or any(group["running"] is None for group in groups):
        return "unknown"
    if not groups:
        return "—"

    running = sum(group["running"] for group in groups)
    expected = sum(group["expected"] for group in groups)
    flag = "! " if running != expected else ""
    return f"{flag}{running}/{expected}"


def site_rows(found, columns=None):
    width = max([12] + [len(site["domain"]) for site in found])
    header = f"{'SITE':<{width}}  {'TYPE':<7}  {'BACKEND':<10}  {'WORKERS':<9}  SCHEDULER"
    rows = []
    for site in found:
        kind = "PHP " + site["php"] if site["php"] else site["type"]
        rows.append(
            f"{site['domain']:<{width}}  {kind:<7}  {site['backend']:<10}  "
            f"{counts(site):<9}  {site['scheduler']}"
        )
    if columns and any(len(row) + 2 > columns for row in rows):
        # Gum reserves two cells for its cursor. Preserve distinct domain names
        # when the complete table would wrap over the next selection.
        header = f"{'SITE':<{width}}  {'WORKERS':<9}  SCHEDULER"
        rows = [
            f"{site['domain']:<{width}}  {counts(site):<9}  {site['scheduler']}"
            for site in found
        ]
        if len(header) + 2 > columns or any(len(row) + 2 > columns for row in rows):
            header = "SITE"
            rows = [site["domain"] for site in found]
    return header, rows


def site_info(site):
    runtime = "PHP " + (site["php"] or "?") if site["type"] == "php" else site["type"]
    if site["laravel"]:
        runtime += " · Laravel"

    return [
        site["domain"] + "   " + site["exposure"],
        "Aliases      " + (", ".join(site["aliases"]) or "—"),
        "Application  " + (site["path"] or site["upstream"] or "—"),
        "Owner        " + (site["user"] or "—"),
        "Runtime      " + runtime,
        "Backend      " + site["backend"],
        "Certificate  " + site["certificate"],
        "Scheduler    " + site["scheduler"],
    ]


def details(site, *, processes=True, workers_only=False):
    lines = [site["domain"]] if workers_only else site_info(site)
    lines.append("Workers      " + counts(site))
    if not processes:
        return "\n".join(lines)

    if site["workers_error"]:
        lines.append(site["workers_error"])
    for group in site["workers"]:
        running = group["running"] if group["running"] is not None else "?"
        lines.append(
            f"  {group['name']}   {group['connection']}   {group['queue']}   "
            f"{running}/{group['expected']}"
        )
        lines.extend("    " + process for process in group["processes"])
    return "\n".join(lines)


def worker_log(group):
    files = logs.worker_files(group["program"])
    if not files:
        page("No worker logs available.")
        return

    # Keep logs accessible when Supervisor is offline or a process has disappeared.
    statuses = {line.split()[0]: line for line in group["processes"]}
    choices = {statuses.get(name, name): path for name, path in files.items()}
    choice = choose("Select a worker process", [*choices, "Back"])
    if choice in (None, "Back"):
        return

    path = choices[choice]
    try:
        page(logs.read_tail(path.parent, path.name))
    except OSError:
        page("Worker log unavailable.")


def inspect(site):
    actions = {"Nginx access log": "access", "Nginx error log": "error"}
    if site["type"] == "php":
        actions["PHP error log"] = "php"
    if site["laravel"]:
        actions["Laravel log"] = "laravel"
        actions["Scheduled tasks"] = "tasks"
        actions["Scheduler history"] = "history"
        actions["Failed queue jobs"] = "failed"

    manage = ["Manage site"] if management.actions(site) else []
    groups = {"Worker log · " + group["name"]: group for group in site["workers"]}

    while True:
        options = ["Site and worker details", *manage, *actions, *groups, "Back"]
        choice = choose(details(site, processes=False), options)
        if choice in (None, "Back"):
            return
        if choice == "Site and worker details":
            page(details(site))
        elif choice == "Manage site":
            if management.manage(site):
                return
        elif choice in groups:
            worker_log(groups[choice])
        elif actions[choice] in ("tasks", "failed", "history"):
            page(site_report(site, actions[choice]))
        else:
            page(logs.snapshot(site, actions[choice]))


def site_report(site, kind):
    if not site["laravel"]:
        return "No Laravel application detected."
    if kind == "history":
        rows = ["Scheduler process exits (UTC)", *schedules.history(site)]
    elif kind == "failed":
        rows = schedules.artisan(site, "queue:failed")
    else:
        rows = schedules.tasks(site)
    return "\n".join([site["domain"], *rows])


def monitoring_report(found):
    lines = ["SCHEDULER EXITS"]
    for site in found:
        if not site["laravel"]:
            continue
        latest = schedules.history(site)[0] if site.get("history_enabled") else "Tracking off"
        lines.append(f"{site['domain']}   {latest}")
    if len(lines) == 1:
        lines.append("No Laravel sites detected.")
    return "\n".join([*lines, "", monitor.report()])


def monitoring_menu(found):
    choice = choose("Server monitoring", ["Monitoring report", "Save baseline", "Back"])
    if choice == "Monitoring report":
        page(monitoring_report(found))
    elif choice == "Save baseline":
        try:
            current = monitor.snapshot()
            page("\n".join(monitor.compare(current)))
            prompt = f"Replace the configuration baseline with this snapshot ({len(current)} files)?"
            if choose(prompt, ["Cancel", "Save baseline"]) == "Save baseline":
                monitor.save(current)
        except (OSError, ValueError) as error:
            page(f"Cannot save baseline. {error}")


def dashboard():
    while True:
        data = inventory()
        header, rows = site_rows(data["sites"], shutil.get_terminal_size().columns)
        title = summary(data) + "\n\n" + ("  " + header if rows else "No enabled managed sites")
        options = [*rows, "Monitoring", "Create site", "Server diagnostics", "Refresh", "Quit"]
        choice = choose(title, options)
        if choice in (None, "Quit"):
            return
        if choice == "Monitoring":
            monitoring_menu(data["sites"])
        elif choice in ("Create site", "Server diagnostics"):
            management.manage(None, choice)
        elif choice != "Refresh":
            inspect(data["sites"][rows.index(choice)])


def main():
    parser = argparse.ArgumentParser(prog="infra", description=__doc__)
    commands = parser.add_subparsers(dest="command")
    report = commands.add_parser("inventory", help="Print a server snapshot")
    report.add_argument("--json", action="store_true")
    commands.add_parser("sites", help="List enabled managed sites")
    commands.add_parser("services", help="Show resources and loaded services")
    site = commands.add_parser("site", help="Inspect a site by domain or alias")
    site.add_argument("domain")
    worker = commands.add_parser("workers", help="Inspect managed Supervisor groups")
    worker.add_argument("domain", nargs="?")
    schedule = commands.add_parser("schedules", help="Inspect cron or list one site's Laravel tasks")
    schedule.add_argument("domain", nargs="?")

    commands.add_parser("monitor", help="Show inventory, backup ages and configuration changes")
    fleet = commands.add_parser("fleet", help="Read monitoring reports over SSH as the current user")
    fleet.add_argument("hosts", nargs="+")
    history = commands.add_parser("history", help="Show scheduler process exit history")
    history.add_argument("domain")
    failed = commands.add_parser("failed", help="List failed Laravel queue jobs")
    failed.add_argument("domain")

    args = parser.parse_args()
    if args.command == "fleet":
        output, success = monitor.fleet(args.hosts)
        print(clean(output))
        if not success:
            sys.exit(1)
        return

    if os.geteuid():
        parser.error("Run with sudo to inspect server configuration.")
    if not args.command:
        if not (sys.stdin.isatty() and sys.stdout.isatty() and shutil.which("gum")):
            parser.error("Interactive mode requires a terminal and Gum. Try 'inventory' for plain output.")
        dashboard()
        return

    if args.command == "services":
        print(clean(summary({"resources": system.resources(), "services": system.services()})))
        return

    data = inventory()
    if args.command == "inventory" and args.json:
        print(json.dumps(data, indent=2))
        return

    found = data["sites"]
    if args.command in ("inventory", "sites", "monitor"):
        if args.command != "sites":
            print(clean(summary(data)), end="\n\n")
        header, rows = site_rows(found)
        print(clean("\n".join([header, *rows]) if rows else "No enabled managed sites"))
        if args.command == "monitor":
            print()
            print(clean(monitoring_report(found)))
        return

    if args.domain:
        found = [site for site in found if args.domain in [site["domain"], *site["aliases"]]]
        if not found:
            parser.error("Unknown site")
    if not found:
        print("No enabled managed sites")
    for site in found:
        if args.command in ("history", "failed"):
            print(clean(site_report(site, args.command)))
        elif args.command == "schedules":
            print(clean(site["domain"] + "   " + site["scheduler"]))
            if args.domain and site["laravel"]:
                print(clean("\n".join(schedules.tasks(site))))
        else:
            print(clean(details(site, workers_only=args.command == "workers")), end="\n\n")


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, BrokenPipeError):
        sys.exit(130)
    except OSError as error:
        sys.exit(f"Inventory unavailable: {error}")

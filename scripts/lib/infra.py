"""Read-only CLI and Gum views over the same server inventory."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import textwrap

sys.path.insert(0, str(Path(__file__).resolve().parent))
from inventory import logs, schedules, sites, system, workers


def inventory():
    root = Path("/")
    found = sites.discover(root)
    system.attach_backends(found, root)
    workers.attach(found, root)
    schedules.attach(found, root)
    return {"resources": system.resources(), "services": system.services(), "sites": found}


def clean(value):
    # Log and Artisan output can contain terminal control sequences.
    return "".join(char if char.isprintable() or char == "\n" else " " for char in value)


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


def choose(header, options):
    result = subprocess.run(
        ["gum", "choose", "--header", clean(header), "--cursor", "❯ "],
        input="\n".join(options), stdout=subprocess.PIPE, text=True,
    )
    selected = result.stdout.rstrip("\n")
    if result.returncode in (1, 130):
        return None
    if result.returncode or selected not in options:
        sys.exit("Gum could not read a selection.")
    return selected


def page(content):
    subprocess.run(["gum", "pager"], input=clean(content), text=True)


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

    groups = {"Worker log · " + group["name"]: group for group in site["workers"]}

    while True:
        options = ["Site and worker details", *actions, *groups, "Back"]
        choice = choose(details(site, processes=False), options)
        if choice in (None, "Back"):
            return
        if choice == "Site and worker details":
            page(details(site))
        elif choice in groups:
            worker_log(groups[choice])
        elif actions[choice] == "tasks":
            page("\n".join(schedules.tasks(site)))
        else:
            page(logs.snapshot(site, actions[choice]))


def dashboard():
    while True:
        data = inventory()
        header, rows = site_rows(data["sites"], shutil.get_terminal_size().columns)
        title = summary(data) + "\n\n" + ("  " + header if rows else "No enabled managed sites")
        choice = choose(title, [*rows, "Refresh", "Quit"])
        if choice in (None, "Quit"):
            return
        if choice != "Refresh":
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

    args = parser.parse_args()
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
    if args.command in ("inventory", "sites"):
        if args.command == "inventory":
            print(clean(summary(data)), end="\n\n")
        header, rows = site_rows(found)
        print(clean("\n".join([header, *rows]) if rows else "No enabled managed sites"))
        return

    if args.domain:
        found = [site for site in found if args.domain in [site["domain"], *site["aliases"]]]
        if not found:
            parser.error("Unknown site")
    if not found:
        print("No enabled managed sites")
    for site in found:
        if args.command == "schedules":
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

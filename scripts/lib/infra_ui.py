"""Shared terminal controls for the interactive dashboard."""

import subprocess
import sys


def clean(value):
    # Log and Artisan output can contain terminal control sequences.
    return "".join(char if char.isprintable() or char == "\n" else " " for char in value)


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

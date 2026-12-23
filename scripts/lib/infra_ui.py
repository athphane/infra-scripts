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

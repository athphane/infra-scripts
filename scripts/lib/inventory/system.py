"""Small Linux snapshots for the dashboard."""

import os
from pathlib import Path
import shutil
import subprocess
import time


def cpu_sample():
    values = list(map(int, Path("/proc/stat").read_text().splitlines()[0].split()[1:9]))
    return sum(values), values[3] + values[4]


def resources():
    total, idle = cpu_sample()
    time.sleep(0.15)
    end, idle_end = cpu_sample()
    cpu = 100 * (1 - (idle_end - idle) / max(1, end - total))

    memory = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        key, value = line.split(":")
        memory[key] = int(value.split()[0])

    disk = shutil.disk_usage("/")
    uptime = int(float(Path("/proc/uptime").read_text().split()[0]))
    return {
        "uptime_seconds": uptime,
        "load": os.getloadavg(),
        "cpu_percent": round(cpu, 1),
        "memory_used": (memory["MemTotal"] - memory["MemAvailable"]) * 1024,
        "memory_total": memory["MemTotal"] * 1024,
        "disk_used": disk.used,
        "disk_total": disk.total,
    }


def services():
    patterns = [
        "nginx", "php*-fpm", "mysql", "mariadb", "postgresql@*",
        "redis-server", "valkey*", "supervisor", "cron", "docker",
    ]
    command = [
        "systemctl", "list-units", "--all", "--plain", "--no-legend", "--no-pager",
        *[name + ".service" for name in patterns],
    ]
    try:
        output = subprocess.check_output(
            command, stderr=subprocess.DEVNULL, text=True, timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return None

    units = {}
    for line in output.splitlines():
        fields = line.split()
        if len(fields) >= 4 and fields[1] != "not-found":
            units[fields[0].removesuffix(".service")] = fields[2]
    return units


def attach_backends(sites, root=Path("/")):
    """Inspect local listeners without sending traffic to the applications."""
    try:
        unix = (root / "proc/net/unix").read_text(errors="replace")
        sockets = set()
        for line in unix.splitlines():
            fields = line.split(maxsplit=7)
            if len(fields) == 8 and fields[3] == "00010000":
                sockets.add(fields[7])
    except OSError:
        sockets = None

    try:
        tcp = (root / "proc/net/tcp").read_text()
        ports = set()
        for line in tcp.splitlines():
            fields = line.split()
            if len(fields) < 4 or fields[3] != "0A":
                continue
            address, port = fields[1].split(":")
            if address in ("0100007F", "00000000"):
                ports.add(int(port, 16))
    except (OSError, ValueError):
        ports = None

    for site in sites:
        if site["type"] == "static":
            site["backend"] = "—"
            continue
        if site["type"] == "php":
            listeners = sockets
            target = f"/run/php/infra-{site['user']}.sock"
        else:
            listeners = ports
            target = int(site["upstream"].rsplit(":", 1)[1])

        if listeners is None:
            site["backend"] = "unknown"
        elif target in listeners:
            site["backend"] = "listening"
        else:
            site["backend"] = "unseen"

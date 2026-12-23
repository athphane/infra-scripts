"""Bounded log snapshots. Open application files only after dropping privileges."""

import os
from pathlib import Path
import pwd
import re
import stat
import subprocess
import sys


def read_tail(directory, pattern):
    files = list(Path(directory).glob(pattern))
    if not files:
        return "No matching logs found."

    path = max(files, key=lambda file: file.lstat().st_mtime)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            return "Expected a regular log file."

        stream.seek(max(0, info.st_size - 131072))
        lines = stream.read(131072).decode(errors="replace").splitlines()
        return str(path) + "\n\n" + "\n".join(lines[-200:])


def worker_files(program):
    directory = Path("/var/log/supervisor") / program
    files = {}
    try:
        for path in sorted(directory.glob(f"{program}-*.log")):
            number = path.stem.removeprefix(program + "-")
            if re.fullmatch(r"[0-9]{2,}", number) and not path.is_symlink():
                files[f"{program}_{number}"] = path
    except OSError:
        return {}
    return files


def snapshot(site, kind):
    try:
        if kind in ("access", "error"):
            return read_tail("/var/log/nginx", f"{site['domain']}.{kind}.log")

        account = pwd.getpwnam(site["user"])
        if account.pw_uid == 0:
            return "Refusing to read application logs as root."

        directory, pattern = ("logs", "php-error.log")
        if kind == "laravel":
            directory, pattern = ("storage/logs", "laravel*.log")

        # The checkout may be inside the administrator's private home.
        return subprocess.check_output(
            [sys.executable, "-IB", "-", str(Path(site["path"]) / directory), pattern],
            input=Path(__file__).read_text(), text=True, stderr=subprocess.DEVNULL,
            user=account.pw_uid, group=account.pw_gid, extra_groups=[], cwd="/", timeout=5,
        )
    except (KeyError, OSError, subprocess.SubprocessError):
        return "Log unavailable."


if __name__ == "__main__":
    print(read_tail(*sys.argv[1:]))

#!/usr/bin/env bash
# Server inventory and interactive management dashboard.
set -euo pipefail

directory=$(dirname "$(realpath "$0")")
exec /usr/bin/python3 -IB "$directory/lib/infra.py" "$@"

#!/usr/bin/env bash
# Read-only server inventory and interactive dashboard.
set -euo pipefail

directory=$(dirname "$(realpath "$0")")
exec /usr/bin/python3 -IB "$directory/lib/infra.py" "$@"

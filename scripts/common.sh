#!/usr/bin/env bash
set -euo pipefail
fail() { echo "Error: $*" >&2; exit 1; }
root() { [[ $EUID == 0 ]] || fail 'Run with sudo on the target server.'; }
name() { [[ $1 =~ ^[a-z][a-z0-9_]{0,30}$ ]] || fail 'Use a lowercase name (letters, digits, underscore; max 31 characters).'; }
domain() { [[ ${#1} -le 253 && $1 =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && $1 == *.* && $1 != *..* ]] || fail 'Use a lowercase DNS hostname.'; }

#!/usr/bin/env bash
#
# Shared Bash helpers for the server scripts.
#
# Usage:
#   source "$(dirname "$0")/common.sh"
#
# Requires lib/runs.sh alongside this file in the scripts directory.
# Source this file; running it directly only defines helpers and exits. It does
# not provision anything, require root by itself, or write files. Keep it beside
# the entry-point scripts, which locate it relative to their invocation path.
#
# Shell behavior:
#   Enables errexit, nounset, and pipefail in the calling shell. Unhandled command
#   failures, unset variable expansions, and failed pipelines stop execution,
#   subject to Bash's normal conditional-command exceptions. run_start installs
#   history/cleanup traps; no rollback is added by the shared helpers.
#
# Functions:
#   run_start SCRIPT TARGET [OPTION...]  Track a validated entry-point run.
#   Entry points may define run_cleanup for cleanup at exit. See lib/runs.sh.
#
#   fail MESSAGE...       Print "Error: MESSAGE" to stderr and exit with status 1.
#   require_root          Require effective UID 0; otherwise call fail.
#   validate_name NAME    Require 1-31 lowercase letters, digits, or underscores,
#                         beginning with a letter.
#   validate_domain HOST  Require at most 253 characters, lowercase letters,
#                         digits, dots, or hyphens, alphanumeric endpoints,
#                         at least one dot, and no consecutive dots.
#
# Validation functions take one required argument and return success silently.
# Domain validation is a basic string check: it does not resolve DNS or enforce
# individual DNS label lengths or each label's hyphen placement.

set -euo pipefail

fail() {
  echo "Error: $*" >&2
  exit 1
}

require_root() {
  [[ $EUID == 0 ]] || fail 'Run with sudo on the target server.'
}

validate_name() {
  [[ $1 =~ ^[a-z][a-z0-9_]{0,30}$ ]] ||
    fail 'Use a lowercase name (letters, digits, underscore; max 31 characters).'
}

validate_domain() {
  local hostname=$1

  [[ ${#hostname} -le 253 &&
     $hostname =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ &&
     $hostname == *.* &&
     $hostname != *..* ]] || fail 'Use a lowercase DNS hostname.'
}

# Loading helpers is side-effect free; entry points explicitly start tracking.
source "$(dirname "${BASH_SOURCE[0]}")/lib/runs.sh"

# Resolve before starting work so a missing build cannot leave a partial site.
infra_binary() {
  local directory binary
  directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
  binary=$directory/../tui/infra-tui
  [[ -x $binary ]] || fail 'Build infra from the checkout root with (cd tui && go build -o infra-tui .)'
  printf '%s\n' "$binary"
}

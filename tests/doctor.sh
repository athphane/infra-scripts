#!/usr/bin/env bash
# Test reporting/counters without probing or modifying a live server.

set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib/doctor.sh
source "$repo_dir/scripts/lib/doctor.sh"
doctor_failures=0
doctor_warnings=0

doctor_check 'successful command' true
doctor_check 'failed command' false
doctor_check 'missing executable' /nonexistent/infra-doctor-test
doctor_report WARN 'test warning'
doctor_report SKIP 'optional software absent'
[[ $doctor_failures == 2 && $doctor_warnings == 1 ]]

# Failure reporting must allow later checks to run.
doctor_check 'continued after failures' true
[[ $doctor_failures == 2 ]]

if bash "$repo_dir/scripts/doctor.sh" --unknown >/dev/null 2>&1; then
  echo 'Invalid argument accepted.' >&2
  exit 1
fi

echo 'Doctor reporting, continuation, and input checks passed.'

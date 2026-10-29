#!/usr/bin/env bash
# Read-only reporting helpers sourced by doctor.sh and its tests.
# Caller initializes doctor_failures/doctor_warnings to zero. doctor_report
# LEVEL MESSAGE prints a finding and updates those counters (PASS/SKIP do not).
# doctor_check MESSAGE COMMAND... runs a bounded check, hides command output,
# and reports PASS/FAIL without stopping later checks. No repair actions occur.

doctor_report() {
  local level=$1
  local message=$2

  printf '%-5s %s\n' "$level" "$message"

  case $level in
    FAIL)
      doctor_failures=$((doctor_failures + 1))
      ;;
    WARN)
      doctor_warnings=$((doctor_warnings + 1))
      ;;
  esac

  return 0
}

doctor_check() {
  local message=$1
  shift

  if timeout 15 "$@" >/dev/null 2>&1; then
    doctor_report PASS "$message"
  else
    doctor_report FAIL "$message"
  fi
}

#!/usr/bin/env bash
# Display recorded history; does not check live configuration or write records.
# Usage: sudo ./status.sh [--json]
# --json emits an array containing all recorded JSON documents.

source "$(dirname "$0")/common.sh"

[[ $# == 0 || ( $# == 1 && $1 == --json ) ]] || fail 'Usage: status.sh [--json]'
require_root

run_directory=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/runs
[[ ! -L ${run_directory%/runs} && ! -L $run_directory ]] ||
  fail 'Refusing symlinked run history directory.'

shopt -s nullglob
records=("$run_directory"/*.json)

if [[ ${1:-} == --json ]]; then
  printf '[\n'
  separator=''
  for record in "${records[@]}"; do
    [[ -f $record && ! -L $record ]] || fail "Invalid run history file: $record"
    printf '%s' "$separator"
    cat -- "$record"
    separator=,$'\n'
  done
  printf ']\n'
  exit 0
fi

if (( ${#records[@]} == 0 )); then
  echo 'No run history recorded. Earlier runs are unknown.'
  exit 0
fi

printf '%-48s %-12s %-21s %s\n' 'SCRIPT / TARGET' 'LAST RESULT' 'LAST STARTED (UTC)' 'LAST SUCCESS (UTC)'
for record in "${records[@]}"; do
  [[ -f $record && ! -L $record ]] || fail "Invalid run history file: $record"
  name=${record##*/}
  printf '%-48s %-12s %-21s %s\n' \
    "${name%.json}" \
    "$(run_field "$record" result)" \
    "$(run_field "$record" started_at)" \
    "$(run_field "$record" last_success_at)"
done

echo 'History only; use doctor.sh for current health. Running can also mean an interrupted run.'

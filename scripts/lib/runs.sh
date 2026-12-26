#!/usr/bin/env bash
# Run history helpers, sourced by common.sh. No files are written until run_start.
# Requires only Bash, coreutils, sed, and flock (available on target Ubuntu hosts).
# Entry points may define run_cleanup for their EXIT cleanup; no other EXIT trap
# may replace ours. Pass only explicitly selected, non-secret metadata to run_start.

run_json_string() {
  local value=$1 character escape number

  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  for ((number = 1; number < 32; number++)); do
    printf -v character '%b' "\\$(printf '%03o' "$number")"
    printf -v escape '\\u%04x' "$number"
    value=${value//"$character"/"$escape"}
  done

  printf '"%s"' "$value"
}

# Read only generated timestamp/result fields, never evaluate the record as code.
# This intentionally does not parse arbitrary JSON or return free-form metadata.
run_field() {
  local file=$1 field=$2

  sed -n "s/^  \"$field\": \"\([A-Za-z0-9_:T.+-]*\)\"[,]\{0,1\}$/\1/p" "$file"
}

run_write_record() {
  local result=$1 finished_at=$2 exit_code=$3 last_success_at=$4
  local pending option separator=''

  pending=$(mktemp "$run_directory/.record.XXXXXX") || return 1

  if ! {
    printf '{\n  "schema_version": 1,\n  "script": '
    run_json_string "$run_script"
    printf ',\n  "target": '
    run_json_string "$run_target"
    printf ',\n  "options": ['
    for option in "${run_options[@]}"; do
      printf '%s' "$separator"
      run_json_string "$option"
      separator=', '
    done
    printf '],\n  "code_sha256": "%s",\n' "$run_code_sha256"
    printf '  "started_at": "%s",\n' "$run_started_at"
    printf '  "result": "%s",\n' "$result"
    printf '  "finished_at": "%s",\n' "$finished_at"
    printf '  "exit_code": %s,\n' "$exit_code"
    printf '  "last_success_at": "%s"\n}\n' "$last_success_at"
  } > "$pending"; then
    rm -f -- "$pending"
    return 1
  fi

  chmod 600 "$pending" && mv -f -- "$pending" "$run_record" || {
    rm -f -- "$pending"
    return 1
  }
}

run_finish() {
  local exit_code=$1 cleanup_code=0 result=failed finished_at

  trap - EXIT
  # Cleanup failures must not turn an incomplete run into a recorded success.
  set +e
  if declare -F run_cleanup >/dev/null; then
    (set -e; run_cleanup)
    cleanup_code=$?
  fi
  if (( exit_code == 0 && cleanup_code != 0 )); then
    exit_code=$cleanup_code
  fi

  finished_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  if (( exit_code == 0 )); then
    result=succeeded
    run_last_success_at=$finished_at
  elif [[ $run_script == doctor && $exit_code == 2 ]]; then
    result=warnings
  fi

  if ! run_write_record "$result" "$finished_at" "$exit_code" "$run_last_success_at"; then
    echo "Error: unable to finalize run history: $run_record (record may remain running)." >&2
    (( exit_code != 0 )) || exit_code=1
  fi

  exit "$exit_code"
}

# Usage: run_start SCRIPT TARGET [NON_SECRET_OPTION...]
# Call after argument/platform validation, before work or existence checks.
# Records are informational: they never skip execution or reconcile the server.
run_start() {
  local scripts_directory record_name last_result directory

  require_root
  run_script=$1
  run_target=$2
  shift 2
  run_options=("$@")

  [[ $run_script =~ ^[a-z][a-z0-9-]*$ &&
     $run_target =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || fail 'Invalid run history identifier.'

  run_directory=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/runs
  for directory in "${run_directory%/runs}" "$run_directory"; do
    [[ ! -L $directory ]] || fail "Refusing symlinked run history directory: $directory"
    mkdir -p -- "$directory"
    [[ -d $directory && -O $directory ]] || fail "Run history directory must be owned by root: $directory"
    chmod 700 "$directory"
  done

  record_name=$run_script
  # A user named "server" is still a distinct rootless Docker target.
  if [[ $run_target != server || $run_script == install-docker ]]; then
    record_name+=-$run_target
  fi
  run_record=$run_directory/$record_name.json
  [[ ! -L $run_record && ! -L $run_directory/$record_name.lock ]] ||
    fail 'Refusing symlinked run history files.'

  # Keep a stable lock inode: deleting lock files would allow overlapping runs.
  exec {run_lock_fd}> "$run_directory/$record_name.lock"
  chmod 600 "$run_directory/$record_name.lock"
  flock -n "$run_lock_fd" || fail "Another run is active for $record_name."

  run_last_success_at=''
  if [[ -f $run_record ]]; then
    run_last_success_at=$(run_field "$run_record" last_success_at)
    last_result=$(run_field "$run_record" result)
    echo "Previous run: ${last_result:-unknown}; last success: ${run_last_success_at:-never recorded}."
  fi

  # Include shared helpers so their changes also change the recorded fingerprint.
  scripts_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
  run_code_sha256=$(
    cd -- "$scripts_directory"
    shopt -s globstar nullglob
    sha256sum "${run_script}.sh" common.sh lib/**/*.sh ../tui/**/*.go ../tui/internal/tools/*.conf lib/**/*.php | sha256sum | cut -d ' ' -f 1
  )
  run_started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  (umask 077; run_write_record running '' null "$run_last_success_at") ||
    fail 'Unable to initialize run history; no work was started.'

  trap 'run_finish "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

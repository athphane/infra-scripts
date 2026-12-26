require_root() { :; }
run_start() { :; }
mysql() {
    if [[ $* == *partial_revokes* ]]; then
        echo "$TEST_PARTIAL_REVOKES"
        return
    fi
    sql=$(cat)
    if [[ $sql == *information_schema* ]]; then
        printf '%s\n' "$sql" > "$TEST_ROOT/preflight.sql"
        echo "${TEST_EXISTING_OBJECTS:-0}"
    else
        printf '%s\n' "$sql" > "$TEST_ROOT/statements.sql"
    fi
}
openssl() { echo 0123456789abcdef; }

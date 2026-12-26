package integration

import (
	"os"
	"testing"
)

func TestMysqlBackup(t *testing.T) {
	f := setup(t)
	f.edit("mysql-backup", "[[ -t 0 ]]", "true")
	f.mock("mysql", `echo "mysql $*" >> "$TEST_ROOT/events"
case "$*" in
 *VERSION*) echo "${MOCK_VERSION:-8.4.6}" ;;
 *SCHEMATA*COUNT*|*COUNT*SCHEMATA*) echo "${MOCK_EXISTS:-1}" ;;
 *ENGINE*) echo "${MOCK_ENGINES:-0}" ;;
 *DEFAULT_CHARACTER_SET_NAME*) printf 'utf8mb4\tutf8mb4_0900_ai_ci\n' ;;
 *@@hostname*) echo destination ;;
 *--execute*) echo "${MOCK_OBJECTS:-0}" ;;
 *--database=app*) cat > "$TEST_ROOT/import.sql"; [[ ! -e $TEST_ROOT/import-error ]] || exit 19 ;;
 *) cat >> "$TEST_ROOT/destructive.sql" ;;
esac`)
	payload := "CREATE TABLE posts (id INT);\nINSERT INTO posts VALUES (42);\n"
	f.write("payload", payload)
	f.mock("mysqldump", `echo "mysqldump $*" >> "$TEST_ROOT/events"
cat "$TEST_ROOT/payload"
[[ ! -e $TEST_ROOT/dump-error ]] || exit 23`)
	archive := "app.sql.gz"
	run := func(code int, action, file string, flags ...string) string {
		return f.run(code, "mysql-backup", append([]string{action, "app", f.path(file)}, flags...)...)
	}
	for _, name := range []string{"mysql", "sys", "information_schema", "performance_schema", "app';DROP", "-app"} {
		f.run(1, "mysql-backup", "backup", name, f.path(archive))
	}
	f.absent("events")
	f.write("dump-error", "")
	run(23, "backup", archive)
	f.remove("dump-error")
	for key, value := range map[string]string{"MOCK_ENGINES": "1", "MOCK_EXISTS": "0", "MOCK_VERSION": "10.11.1-MariaDB"} {
		t.Setenv(key, value)
		run(1, "backup", archive)
		t.Setenv(key, "")
	}
	f.absent(archive)
	run(0, "backup", archive)
	marker := "state/mysql-backup-app.last"
	f.mode(marker, 0600)
	f.write(marker, "2025-01-01T00:00:00Z\n")
	f.mode(archive, 0600)
	f.equal(f.command(0, "gzip", "-dc", archive), payload)
	f.contains(
		f.read("events"),
		"mysqldump --no-defaults",
		"--single-transaction",
		"--routines",
		"--events",
		"--triggers",
		"--set-gtid-purged=OFF",
		"--skip-databases",
		"--no-tablespaces",
	)
	original := f.read(archive)
	run(1, "backup", archive)
	f.equal(f.read(archive), original)
	f.link(archive, "link.sql.gz")
	run(1, "backup", "link.sql.gz")
	run(1, "restore", "link.sql.gz")

	f.input = "app\n"
	t.Setenv("MOCK_OBJECTS", "2")
	run(1, "restore", archive)
	f.write("broken.sql.gz", original[:len(original)-5])
	run(1, "restore", "broken.sql.gz", "--replace")
	t.Setenv("MOCK_OBJECTS", "0")
	f.write("empty.sql.gz", f.command(0, "gzip", "-c", "/dev/null"))
	run(1, "restore", "empty.sql.gz")
	for _, answer := range []string{"wrong\n", ""} {
		f.input = answer
		run(1, "restore", archive)
	}
	f.absent("import.sql")
	f.input = "app\n"
	run(0, "restore", archive)
	f.equal(f.read("import.sql"), payload)
	f.absent("destructive.sql")

	t.Setenv("MOCK_OBJECTS", "2")
	f.input = "wrong\n"
	run(1, "restore", archive, "--replace")
	f.input = "app\n"
	f.write("dump-error", "")
	run(23, "restore", archive, "--replace")
	f.absent("destructive.sql")
	f.remove("dump-error")
	f.contains(run(0, "restore", archive, "--replace"), "Backup saved")
	snapshot := f.one("state/backups/*.sql.gz")
	f.mode(snapshot, 0600)
	f.equal(f.command(0, "gzip", "-dc", snapshot), payload)
	f.equal(f.read(marker), "2025-01-01T00:00:00Z\n")
	sql := f.read("destructive.sql")
	f.contains(sql, "DROP DATABASE `app`;", "CREATE DATABASE `app` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;")
	f.reject(sql, "USER", "GRANT")
	t.Setenv("MOCK_OBJECTS", "0")
	f.write("import-error", "")
	run(1, "restore", archive)

	defaults := f.path("client.cnf")
	f.write("client.cnf", "[client]\nuser=root\npassword=private-secret\n")
	f.must(os.Chmod(defaults, 0644))
	run(1, "backup", "config.sql.gz", "--defaults-file", defaults)
	f.must(os.Chmod(defaults, 0600))
	out := run(0, "backup", "config.sql.gz", "--defaults-file", defaults)
	f.contains(f.read("events"), "mysqldump --defaults-file="+defaults)
	f.reject(out+f.read("events")+f.read("state/runs/mysql-backup-app.json"), "private-secret")
}

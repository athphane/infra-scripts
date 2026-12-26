package integration

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

func (f *fixture) data(name string) string {
	f.Helper()
	b, err := os.ReadFile("testdata/" + name)
	f.must(err)
	return string(b)
}

func TestLaravelWorker(t *testing.T) {
	php := os.Getenv("PHP_TEST_BINARY")
	if php == "" {
		php, _ = exec.LookPath("php")
		if _, err := os.Stat("/usr/bin/php"); err == nil {
			php = "/usr/bin/php"
		}
	}
	if php != "" {
		t.Run("preflight", func(t *testing.T) { testPreflight(t, php) })
	}
	f := setup(t)
	f.account()
	f.dirs("conf.d logs")
	for _, file := range []string{"artisan", "composer.json", "bootstrap/app.php"} {
		f.write("app/"+file, "")
	}
	f.write("supervisord.conf", "[supervisord]\n[include]\nfiles="+f.path("conf.d/*.conf")+"\n")
	f.edit(
		"laravel-worker",
		"/usr/bin/php$version",
		f.path("bin/php$version"),
		"/etc/supervisor/supervisord.conf",
		f.path("supervisord.conf"),
		"/etc/supervisor/conf.d",
		f.path("conf.d"),
		"/var/log/supervisor",
		f.path("logs"),
	)
	f.mock("chown", ":")
	f.mock("install", f.data("install.bash"))
	f.mock("systemctl", `echo "systemctl $*" >> "$TEST_ROOT/events"
[[ ! -e "$TEST_ROOT/daemon-stopped" ]]`)
	f.mock("php8.4", `[[ $USER == site && $LOGNAME == site && $PATH == /usr/local/bin:/usr/bin:/bin ]]
printf '%s\n' "$@" > "$HOME/../php-arguments"
cat > "$HOME/../helper-stream"
[[ ! -e "$HOME/../preflight-error" ]]`)
	paths := strings.NewReplacer("{main}", f.path("supervisord.conf"), "{events}", f.path("events"), "{work}", f.root, "{config_directory}", f.path("conf.d"))
	f.mock("supervisorctl", paths.Replace(f.data("supervisorctl.bash")))
	run := func(code int, args ...string) {
		f.run(code, "laravel-worker", append([]string{"site", f.path("app"), "8.4", "redis"}, args...)...)
	}
	config := "conf.d/infra-laravel-site-default.conf"
	for _, args := range [][]string{
		{"--processes", "0"},
		{"--timeout", "60", "--stopwaitsecs", "60"},
		{"--timeout", "08"},
		{"--tries", "-1"},
		{"--processes", "999999999999"},
		{"--name", "../escape"},
		{"--queue", "default;evil"},
		{"--queue", "default,,high"},
		{"--sleep", "3\nnumprocs=9"},
		{"--memory", "0"},
		{"--visibility-timeout", "0"},
		{"--unknown", "x"},
		{"--timeout"},
	} {
		run(1, args...)
	}
	f.run(1, "laravel-worker", "root", f.path("app"), "8.4", "redis")
	f.run(1, "laravel-worker", "site", f.path("app"), "8.4", "--bad")
	f.write("preflight-error", "")
	run(1)
	f.absent(config)
	f.remove("preflight-error")

	run(0, "--processes", "2", "--queue", "high,default")
	generated := f.read(config)
	if bin := os.Getenv("SUPERVISOR_TEST_BIN"); bin != "" {
		f.supervisorSmoke(bin, generated)
	}
	f.contains(
		generated,
		"user=site",
		"numprocs=2",
		"autorestart=true",
		"stopasgroup=true",
		"killasgroup=true",
		"stopwaitsecs=3600",
		"umask=027",
		"--queue=high,default",
		"--timeout=60",
		"--tries=3",
		"--max-time=3600",
		"%(process_num)02d.log",
		"stdout_logfile_maxbytes=10MB",
	)
	f.equal(f.read("helper-stream"), f.read("scripts/lib/laravel-worker-preflight.php"))
	f.contains(f.read("php-arguments"), f.path("app")+"\nredis\n60\n\n")
	f.contains(f.read("events"), "ctl update infra-laravel-site-default\n")
	f.reject(f.read("events"), "ctl update all", "restart")
	f.mode(config, 0644)
	f.mode("logs/infra-laravel-site-default", 0700)
	before, err := os.Stat(f.path(config))
	f.must(err)
	run(0, "--processes", "2", "--queue", "high,default")
	after, err := os.Stat(f.path(config))
	f.must(err)
	if !os.SameFile(before, after) || before.ModTime() != after.ModTime() {
		t.Fatal("identical config rewritten")
	}
	run(0, "--processes", "3", "--queue", "{high},{default}", "--timeout", "65")
	f.contains(f.read(config), "numprocs=3")
	backup := f.one("state/backups/*.conf.*")
	f.equal(f.read(backup), generated)
	f.mode(backup, 0600)

	run(0, "--name", "emails", "--queue", "emails", "--backoff", "10")
	emails := "conf.d/infra-laravel-site-emails.conf"
	f.contains(f.read(emails), "--queue=emails")
	f.write(emails, "[program:handwritten]\n")
	run(1, "--name", "emails")
	f.equal(f.read(emails), "[program:handwritten]\n")
	f.remove(emails)
	f.link(f.path(config), emails)
	run(1, "--name", "emails")
	saved := f.read(config)
	f.write("reread-error", "")
	run(1)
	f.equal(f.read(config), saved)
	run(1, "--name", "rejected")
	f.absent("conf.d/infra-laravel-site-rejected.conf")
	f.remove("reread-error")
	for _, marker := range []string{"update-error", "health-error"} {
		f.write(marker, "")
		run(1)
		f.remove(marker)
	}

	f.edit(
		"install-supervisor",
		"[[ -d /run/systemd/system ]]",
		"true",
		"/etc/supervisor/supervisord.conf",
		f.path("supervisord.conf"),
	)
	f.write("scripts/lib/packages.sh", f.read("scripts/lib/packages.sh")+`
require_ubuntu() { :; }
refresh_packages() { echo apt-update >> "$TEST_ROOT/events"; }
install_packages() { echo "apt-install $*" >> "$TEST_ROOT/events"; }
`)
	f.mock("supervisorctl", `[[ $1 == -c && $3 == pid ]]
echo 123`)
	f.run(0, "install-supervisor")
	f.contains(f.read("events"), "apt-install supervisor", "systemctl enable --now supervisor")
}

func testPreflight(t *testing.T, php string) {
	root, err := os.MkdirTemp("../../", ".worker-preflight-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)
	f := &fixture{T: t, root: root}
	f.write("vendor/autoload.php", "<?php\n")
	f.write("bootstrap/app.php", f.data("bootstrap.php"))
	source, err := os.ReadFile("../../scripts/lib/laravel-worker-preflight.php")
	f.must(err)
	check := func(code int, config, visibility string) string {
		f.write("bootstrap/queue.json", config)
		cmd := exec.Command(php, "/dev/stdin", ".", "test", "60", visibility)
		cmd.Dir = root
		cmd.Stdin = strings.NewReader(string(source))
		out, err := cmd.CombinedOutput()
		if cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != code {
			t.Fatalf("%s: %v %s", config, err, out)
		}
		return string(out)
	}
	for _, driver := range []string{"database", "redis", "beanstalkd"} {
		check(0, `{"driver":"`+driver+`","retry_after":65}`, "")
	}
	for _, driver := range []string{"sync", "null", "deferred", "background", "failover", "custom"} {
		check(1, `{"driver":"`+driver+`","retry_after":90}`, "")
	}
	for _, params := range []string{
		`"retry_after":64`, `"retry_after":0`, `"retry_after":90,"block_for":0`, `"retry_after":90,"block_for":"0"`,
	} {
		check(1, `{"driver":"redis",`+params+"}", "")
	}
	check(0, `{"driver":"redis","retry_after":90,"block_for":5}`, "")
	check(1, `{"driver":"redis"}`, "")
	check(1, `{"driver":"sqs"}`, "")
	check(0, `{"driver":"sqs"}`, "90")
	check(1, `{"driver":"sqs"}`, "60")
	check(1, `{"driver":"database","retry_after":90}`, "90")
	f.write("bootstrap/app.php", `<?php throw new Exception("private details");`)
	f.reject(check(1, `{"driver":"redis","retry_after":90}`, ""), "private details")
}

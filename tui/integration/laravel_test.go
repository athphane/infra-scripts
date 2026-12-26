package integration

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

func (f *fixture) account() {
	f.mock("getent", `echo "site:x:1001:1001::$TEST_ROOT/home:/bin/bash"`)
	f.mock("runuser", `shift 3
exec "$@"`)
	f.mock("id", `case ${@: -1} in
 site) echo 1001 ;;
 root) echo 0 ;;
 *) exit 1 ;;
esac`)
}

func TestLaravel(t *testing.T) {
	f := setup(t)
	f.account()
	f.edit(
		"laravel",
		"[[ -t 0 ]]",
		"true",
		"base=/srv/www/$host",
		"base="+f.path("site"),
		"PATH=/usr/local/bin:/usr/bin:/bin",
		"PATH="+os.Getenv("PATH"),
	)
	f.mock("php-fpm8.4", ":")
	f.write("scripts/site.sh", `mkdir -p "$TEST_ROOT/site"/{public,tmp/sessions,logs}
echo site >> "$TEST_ROOT/events"`)
	f.write("scripts/database.sh", `echo database >> "$TEST_ROOT/events"
[[ ! -e "$TEST_ROOT/fail-database" ]]`)
	f.mock("git", `echo git >> "$HOME/../events"
[[ ! -e "$HOME/../fail-clone" ]] || exit 23
checkout="${@: -1}"
mkdir -p "$checkout"/{.git,public,storage}
touch "$checkout/artisan" "$checkout/composer.json" "$checkout/.env.example"`)

	run := func(code int) string { return f.run(code, "laravel", "example.com", "site", "example-org/app", "8.4") }
	f.run(1, "laravel", "example.com", "bad-user", "example-org/app", "8.4")
	f.run(1, "laravel", "example.com", "site", "https://github.com/example-org/app", "8.4")
	f.absent("events")

	f.input = "stop\n"
	out := run(1)
	key := "home/.ssh/infra_deploy_ed25519"
	saved := f.read(key)
	f.reject(out, saved)
	f.contains(out, strings.TrimSpace(f.read(key+".pub")))
	f.mode(key, 0600)
	f.equal(f.read("events"), "site\n")
	f.contains(f.read("home/.ssh/config"), "Host github.com", f.path(key), "StrictHostKeyChecking ask")

	f.input = "continue\n"
	f.write("fail-clone", "")
	run(23)
	f.equal(f.read(key), saved)
	f.remove("fail-clone")
	f.reject(run(0), "DB_PASSWORD")
	f.equal(f.read("events"), "site\ngit\ngit\ndatabase\n")
	f.absent("site/.env")

	f.write("site/artisan", "deployed")
	f.input = ""
	run(0)
	f.equal(f.read("site/artisan"), "deployed")
	f.run(1, "laravel", "example.com", "site", "example-org/other", "8.4")
	f.remove("state/laravel/example.com/database.done")
	f.remove("state/laravel/example.com/database.started")
	f.write("fail-database", "")
	run(1)
	f.contains(run(1), "Database creation was interrupted")
	f.equal(f.read("events"), "site\ngit\ngit\ndatabase\ndatabase\n")
}

func TestGithubDeploy(t *testing.T) {
	f := setup(t)
	f.account()
	git := func(args ...string) string {
		return strings.TrimSpace(f.command(0, "git", append([]string{"-C", f.path("app")}, args...)...))
	}
	f.dirs("app")
	git("init", "-q")
	git("remote", "add", "origin", "https://github.com/example-org/app.git")
	config := "home/.ssh/config"
	original := "Host internal\n HostName internal.example.com\n Port 2222\nHost *\n User original\n"
	f.write(config, original)
	key := "home/.ssh/key"
	checkout := func(code int) string {
		return f.command(code, binary, "_tool", "github", "checkout", f.path(key), f.path("app"))
	}
	f.reject(checkout(0), "PRIVATE KEY")
	f.equal(git("remote", "get-url", "origin"), "git@github.com:example-org/app.git")
	saved, settings := f.read(key), f.read(config)
	checkout(0)
	f.equal(f.read(f.one(config+".infra-backup-*")), original)
	f.equal(f.read(config), settings)
	f.mode(key, 0600)
	f.mode(config, 0600)
	options := func(host string) string { return f.command(0, "ssh", "-G", "-F", f.path(config), host) }
	f.contains(options("github.com"), "user git", "identityfile "+f.path(key), "identitiesonly yes", "stricthostkeychecking ask")
	f.contains(options("internal"), "hostname internal.example.com", "port 2222", "user original")
	for _, remote := range []string{
		"https://git.example.com/example-org/app",
		"git@github.com:example-org/..",
		"git@github.com-evil.example:example-org/app.git",
		"git@github.com-iuser_bad:example-org/app.git",
		"https://github.com/example-org/app?bad",
	} {
		git("remote", "set-url", "origin", remote)
		checkout(1)
		f.equal(f.read(config), settings)
	}
	legacy := "git@github.com-iuser_3:example-org/app.git"
	git("remote", "set-url", "origin", legacy)
	f.remove(key + ".pub")
	checkout(1)
	f.equal(f.read(key), saved)

	f.remove(config)
	git("config", "core.sshCommand", "ssh -i previous-key")
	f.mock("git", `if [[ " $* " == *" ls-remote "* ]]; then
 touch "$HOME/probe"
 [[ ! -f "$HOME/fail" ]] || exit 23
else
 exec /usr/bin/git "$@"
fi`)
	f.edit("github-deploy", "PATH=/usr/local/bin:/usr/bin:/bin", "PATH="+os.Getenv("PATH"))
	run := func(code int) string { return f.run(code, "github-deploy", f.path("app")) }
	f.contains(run(1), "Run interactively")
	f.edit("github-deploy", "[[ -t 0 ]]", "true")
	f.input = "stop\n"
	f.contains(run(1), "Public key:")
	f.absent(config)
	f.absent("home/probe")
	f.equal(git("config", "remote.origin.url"), legacy)
	f.equal(git("config", "core.sshCommand"), "ssh -i previous-key")
	workflowKey := f.read("home/.ssh/github_deploy")
	f.input = ""
	f.contains(run(1), "Input closed")
	f.input = "continue\n"
	f.write("home/fail", "")
	f.reject(run(23), "access is ready")
	f.remove("home/fail")
	f.contains(run(0), "access is ready")
	f.equal(f.read("home/.ssh/github_deploy"), workflowKey)
	f.equal(git("config", "remote.origin.url"), "git@github.com:example-org/app.git")
	f.command(1, "git", "-C", "app", "config", "--get", "core.sshCommand")
}

func TestLaravelScheduler(t *testing.T) {
	env := os.Environ()
	f := setup(t)
	f.account()
	app := f.path("app")
	f.edit("laravel-scheduler", "php_binary=/usr/bin/php$version", "php_binary=$FIXTURE_BIN/php$version")
	f.mock("systemctl", `[[ $* == 'is-active --quiet cron' && ! -e $TEST_ROOT/cron-stopped ]]`)
	f.mock("php8.4", "exit 99")
	f.mock("php8.5", "exit 99")
	raw, err := os.ReadFile("testdata/crontab.bash")
	f.must(err)
	f.mock("crontab", string(raw))
	f.write("app/artisan", "")
	f.write("app/composer.json", "")
	run := func(code int) string { return f.run(code, "laravel-scheduler", "site", app, "8.4") }
	for _, args := range [][]string{
		{"site"},
		{"root", app, "8.4"},
		{"missing", app, "8.4"},
		{"site", "relative", "8.4"},
		{"site", app + "%", "8.4"},
		{"site", app, "8.4;echo"},
		{"site", app, "9.9"},
	} {
		f.run(1, "laravel-scheduler", args...)
	}
	run(1)
	f.write("app/vendor/autoload.php", "")
	f.write("cron-stopped", "")
	run(1)
	f.absent("writes")
	f.remove("cron-stopped")
	run(0)
	installed := f.read("crontab")
	f.contains(
		installed,
		"* * * * * cd '"+app+"' && "+f.path("bin/php8.4")+" artisan schedule:run",
		"# END infra-scripts laravel-scheduler\n",
	)
	f.mock("logger", `echo "$*" > "$TEST_ROOT/event"`)
	command := strings.SplitN(strings.Split(installed, "\n")[1], " ", 6)[5]
	f.command(99, "sh", "-c", strings.ReplaceAll(command, "/usr/bin/logger", f.path("bin/logger")))
	f.equal(f.read("event"), "-t infra-scheduler -- "+app+" exit=99\n")

	f.write("generated", strings.ReplaceAll(installed, f.path("bin"), "/usr/bin"))
	check := exec.Command("go", "test", "-count=1", "-run", "^TestInstalledScheduler$", ".")
	check.Dir = ".."
	check.Env = append(env, "INFRA_TEST_CRONTAB="+f.path("generated"), "INFRA_TEST_APP="+app)
	if out, err := check.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	f.contains(run(0), "already configured")
	backup := f.one("state/backups/crontab-*")
	f.mode(backup, 0600)
	f.equal(f.read(backup), "")
	f.equal(f.read("writes"), "installed\n")

	original := "SHELL=/bin/sh\nMAILTO=ops@example.com\n# php artisan schedule:run\n15 2 * * * /usr/local/bin/backup\n"
	f.write("crontab", original+installed)
	f.run(0, "laravel-scheduler", "site", app, "8.5")
	updated := f.read("crontab")
	f.contains(updated, original, "php8.5 artisan schedule:run")
	f.reject(updated, "php8.4")
	f.write("read-error", "")
	f.contains(run(1), "Unable to read")
	f.equal(f.read("crontab"), updated)
	f.remove("read-error")
	for _, bad := range []string{
		"* * * * * php artisan schedule:run\n",
		"@reboot php artisan schedule:work\n",
		"# BEGIN infra-scripts laravel-scheduler\n",
		"# END infra-scripts laravel-scheduler\n", installed + installed,
	} {
		f.write("crontab", bad)
		run(1)
		f.equal(f.read("crontab"), bad)
	}
	f.write("crontab", original)
	f.write("install-error", "")
	run(23)
	f.equal(f.read("crontab"), original)
	f.equal(f.read("writes"), "installed\ninstalled\n")
}

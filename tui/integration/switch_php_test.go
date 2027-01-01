package integration

import (
	"os"
	"strings"
	"testing"
)

func TestSwitchPHP(t *testing.T) {
	f := setup(t)
	f.account()
	f.redirect("switch-php", "/etc/nginx /etc/php /srv/www /etc/supervisor /proc/net/unix")
	f.edit("switch-php",
		"owner=$(stat -c %U \"$project\")", "owner=site",
		"-x $php", "-x $TEST_ROOT/bin/php$target",
		"bash \"$php\" \"$composer\"", "bash \"$TEST_ROOT/bin/php$target\" \"$composer\"",
		"PATH=/usr/local/bin:/usr/bin:/bin", "PATH="+os.Getenv("PATH"),
	)
	app := f.path("srv/www/example.com")
	for _, file := range []string{"artisan", "vendor/autoload.php", "composer.json", "composer.lock"} {
		f.write("srv/www/example.com/"+file, "")
	}
	f.dirs("etc/nginx/sites-enabled")
	site := "etc/nginx/sites-available/example.com"
	f.write(site, "listen 127.0.0.1:8080;\nserver_name example.com;\nroot "+app+"/public;\nfastcgi_pass unix:/run/php/infra-site.sock;\n")
	f.link(f.path(site), "etc/nginx/sites-enabled/example.com")

	old := "etc/php/8.4/fpm/pool.d/infra-site.conf"
	next := strings.Replace(old, "8.4", "8.5", 1)
	pool := "[site]\nuser = site\nlisten = /run/php/infra-site.sock\nphp_admin_value[open_basedir] = " + app + "/\npm.max_children = 23\n"
	f.write(old, pool)
	for _, version := range []string{"8.4", "8.5"} {
		f.dirs("etc/php/" + version + "/fpm/pool.d")
		f.write("etc/php/"+version+"/fpm/php.ini", "")
		f.mock("php-fpm"+version, ":")
		f.mock("php"+version, `echo "$*" >> "$HOME/../checks"
[[ ! -f "$HOME/../incompatible" ]]`)
	}
	f.mock("nginx", ":")
	f.mock("composer", ":")
	const listener = "0 0 0 00010000 0 0 0 /run/php/infra-site.sock\n"
	f.write("proc/net/unix", listener)
	f.mock("systemctl", `if [[ $1 == reload ]]; then
  version=${2#php}
  version=${version%-fpm}
  if [[ -e "$TEST_ROOT/etc/php/$version/fpm/pool.d/infra-site.conf" ]]; then
    echo '0 0 0 00010000 0 0 0 /run/php/infra-site.sock' > "$TEST_ROOT/proc/net/unix"
  else
    : > "$TEST_ROOT/proc/net/unix"
  fi
fi`)
	f.mock("curl", `[[ ${@: -1} == http://example.com:8080/up ]]
if [[ -e "$TEST_ROOT/unhealthy" && -e "$TEST_ROOT/etc/php/8.5/fpm/pool.d/infra-site.conf" ]]; then
  rm "$TEST_ROOT/unhealthy"
  echo 502
else
  echo 200
fi`)
	worker := "etc/supervisor/conf.d/infra-laravel-site-mail.conf"
	group := "# Managed by infra-scripts laravel-worker: site/mail\n[program:infra-laravel-site-mail]\ndirectory=" + app + "\nuser=site\nnumprocs=1\ncommand=/usr/bin/php8.4 " + app + "/artisan queue:work redis --queue=mail\n"
	f.write(worker, group)
	agent := "etc/supervisor/conf.d/infra-nightwatch-site.conf"
	config := "# Managed by infra-scripts laravel-nightwatch: site\n[program:infra-nightwatch-site]\ndirectory=" + app + "\nuser=site\nnumprocs=1\ncommand=/usr/bin/php8.4 " + app + "/artisan nightwatch:agent --listen-on=127.0.0.1:2408\n"
	f.write(agent, config)
	f.mock("supervisorctl", `if [[ $3 == status ]]; then
  echo 'mail RUNNING'
elif [[ $3 == update && -e "$TEST_ROOT/reject" ]]; then
  rm "$TEST_ROOT/reject"
  exit 1
fi`)
	cron := "0 1 * * * echo php8.4\n# BEGIN infra-scripts laravel-scheduler\n* * * * * cd '" + app + "' && /usr/bin/php8.4 artisan schedule:run >> /dev/null 2>&1\n# END infra-scripts laravel-scheduler\n"
	f.write("table", cron)
	f.mock("crontab", `if [[ $3 == -l ]]; then
  cat "$TEST_ROOT/table"
else
  cp "$3" "$TEST_ROOT/table"
  if [[ -e "$TEST_ROOT/cron-failure" ]]; then
    rm "$TEST_ROOT/cron-failure"
    exit 1
  fi
fi`)

	run := func(code int, version string) string {
		return f.run(code, "switch-php", "example.com", version, "/up")
	}
	unchanged := func() {
		f.equal(f.read(old), pool)
		f.absent(next)
		f.equal(f.read(worker), group)
		f.equal(f.read(agent), config)
		f.equal(f.read("table"), cron)
	}
	f.contains(run(0, "8.4"), "already uses")
	f.contains(f.command(1, "flock", app, "bash", f.path("scripts/switch-php.sh"), "example.com", "8.5"), "deployment is running")
	f.write(next, pool)
	f.contains(run(1, "8.5"), "exactly one")
	f.remove(next)
	run(1, "8.5;id")
	run(1, "9.0")
	f.write("incompatible", "")
	run(1, "8.5")
	f.remove("incompatible")
	unchanged()
	for _, failure := range []string{"unhealthy", "reject", "cron-failure"} {
		f.write(failure, "")
		f.contains(run(1, "8.5"), "Restored PHP 8.4")
		unchanged()
	}
	f.absent("unhealthy")
	f.absent("reject")
	f.absent("cron-failure")
	run(0, "8.5")
	f.contains(f.read("checks"), "check-platform-reqs --no-dev", "artisan --version", "/fpm/php.ini")
	f.absent(old)
	f.equal(f.read(agent), strings.Replace(config, "php8.4", "php8.5", 1))
	f.equal(f.read(next), pool)
	f.equal(f.read(worker), strings.Replace(group, "php8.4", "php8.5", 1))
	f.equal(f.read("table"), strings.Replace(cron, "/usr/bin/php8.4", "/usr/bin/php8.5", 1))
	run(0, "8.4")
	unchanged()

	f.remove(worker)
	f.remove(agent)
	f.write("table", "0 0 * * * echo unchanged\n")
	run(0, "8.5")
	f.absent(worker)
	f.equal(f.read("table"), "0 0 * * * echo unchanged\n")
}

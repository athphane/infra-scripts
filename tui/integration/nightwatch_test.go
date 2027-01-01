package integration

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestNightwatchInstall(t *testing.T) {
	f := setup(t)
	f.account()
	f.redirect("laravel-nightwatch", "/srv/www /etc/supervisor")
	f.edit("laravel-nightwatch", "/usr/bin/php$version", f.path("bin/php$version"))
	f.mock("stat", "echo site")
	f.mock("systemctl", ":")
	f.mock("supervisorctl", `echo "$*" >> "$TEST_ROOT/events"
 case "$3" in
 reread) [[ ! -f "$TEST_ROOT/reject" ]] ;;
 status) echo 'infra-nightwatch-site RUNNING pid 42' ;;
 esac`)
	f.mock("php8.4", `[[ $USER == site ]]
 echo "$*" >> "$HOME/../php-events"
 if [[ $1 == /dev/stdin && $2 == 2407 ]]; then echo 2408; fi`)
	f.write("srv/www/example.com/artisan", "")
	f.write("srv/www/example.com/vendor/laravel/nightwatch/composer.json", "{}")
	f.write("etc/supervisor/conf.d/infra-nightwatch-other.conf", "command=php artisan nightwatch:agent --listen-on=127.0.0.1:2407\n")
	run := func(code int) { f.run(code, "laravel-nightwatch", "site", "example.com", "8.4") }
	config := "etc/supervisor/conf.d/infra-nightwatch-site.conf"
	f.write("reject", "")
	run(1)
	f.absent(config)
	f.remove("reject")
	run(0)
	f.contains(f.read(config), "user=site", "nightwatch:agent --listen-on=127.0.0.1:2408", "autorestart=true")
	f.contains(f.read("events"), "update infra-nightwatch-site")
	f.contains(f.read("php-events"), "--verify 2408", "artisan nightwatch:status")
	run(1)
}

func TestNightwatchPort(t *testing.T) {
	php := os.Getenv("PHP_TEST_BINARY")
	if php == "" {
		php, _ = exec.LookPath("php")
	}
	if php == "" {
		t.Skip("PHP unavailable")
	}
	root, err := os.MkdirTemp("../../", ".agent-preflight-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)
	f := fixture{T: t, root: root}
	f.write("vendor/autoload.php", "<?php")
	f.write("bootstrap/app.php", `<?php
return new class {
 function make($name) {return $this;}
 function bootstrap() {}
 function environmentFilePath() {return '.env';}
 function get($key) {
  $settings = parse_ini_file('.env');
  return match ($key) {
   'nightwatch.token' => $settings['NIGHTWATCH_TOKEN'] ?? null,
   'nightwatch.enabled' => true,
   'nightwatch.ingest.uri' => $settings['NIGHTWATCH_INGEST_URI'] ?? '127.0.0.1:2407',
  };
 }
};`)
	source, err := os.ReadFile("../../scripts/lib/nightwatch-preflight.php")
	f.must(err)
	f.input = string(source)
	f.write(".env", "")
	f.contains(f.command(1, php, "/dev/stdin"), "NIGHTWATCH_TOKEN")
	f.write(".env", "NIGHTWATCH_TOKEN=example\n")
	port := strings.TrimSpace(f.command(0, php, "/dev/stdin", "2407", "2408"))
	if port == "2407" || port == "2408" {
		t.Fatal(port)
	}
	f.equal(f.read(".env"), "NIGHTWATCH_TOKEN=example\n\nNIGHTWATCH_INGEST_URI=127.0.0.1:"+port+"\n")
	f.command(0, php, "/dev/stdin", "--verify", port)
	f.command(1, php, "/dev/stdin", port)
}

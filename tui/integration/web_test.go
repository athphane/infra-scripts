package integration

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

func TestWebPerformance(t *testing.T) {
	f := setup(t)
	f.redirect("web-performance", "/etc/ /usr/lib/ /root/")
	f.dirs("etc/nginx/conf.d etc/nginx/sites-enabled etc/php/8.4/fpm/conf.d root")
	for _, name := range []string{"filter", "static"} {
		f.write("usr/lib/nginx/modules/ngx_http_brotli_"+name+"_module.so", "")
	}
	main, site := "etc/nginx/nginx.conf", "etc/nginx/sites-available/example.com"
	original := "server {\n    root /srv/www/example.com/public;\n    location / { try_files $uri /index.php; }\n}\n"
	f.write(main, "events {}\nhttp { include "+f.path("etc/nginx/conf.d/*.conf")+"; }\n")
	f.write(site, original)
	f.link(f.path(site), "etc/nginx/sites-enabled/example.com")
	f.mock("php-fpm8.4", `if [[ $* == *-m* ]]; then echo 'Zend OPcache'; seq 20000; fi`)
	f.mock("nginx", `if [[ $* == *-t* ]]; then
 n=$(cat "$TEST_ROOT/count")
 echo "$((n+1))" > "$TEST_ROOT/count"
 [[ ${FAIL_TEST:-} != $((n+1)) ]] || exit 9
fi`)
	f.mock("systemctl", `if [[ $* == "reload nginx" && -e $TEST_ROOT/fail ]]; then
 rm "$TEST_ROOT/fail"
 exit 7
fi`)
	run := func(code int) {
		f.write("count", "0")
		f.run(code, "web-performance", "8.4", "example.com")
	}
	before := f.read(main)
	t.Setenv("FAIL_TEST", "2")
	run(-1)
	f.equal(f.read(main), before)
	f.equal(f.read(site), original)
	f.absent("etc/nginx/conf.d/infra-performance.conf")
	t.Setenv("FAIL_TEST", "")
	run(0)
	assets := "etc/nginx/snippets/infra-static-assets.conf"
	settings := "etc/php/8.4/fpm/conf.d/99-infra-performance.ini"
	baseline := map[string]string{}
	for _, name := range []string{site, main, assets, settings, "etc/nginx/conf.d/infra-performance.conf"} {
		baseline[name] = f.read(name)
	}
	run(0)
	for name, value := range baseline {
		f.equal(f.read(name), value)
	}
	f.write("fail", "")
	run(-1)
	for name, value := range baseline {
		f.equal(f.read(name), value)
	}
	f.contains(f.read(settings), "opcache.validate_timestamps=1", "opcache.validate_permission=1", "xdebug.mode=off")
	custom := strings.Replace(original, "    location /", "    location /images/ { }\n    location /", 1)
	f.write(site, custom)
	run(-1)
	f.equal(f.read(site), custom)
	f.equal(f.read(main), baseline[main])

	rules := f.read(assets)
	f.reject(rules, "always", "fastcgi_cache")
	patterns := regexp.MustCompile(`location ~\* '(.+)' \{`).FindAllStringSubmatch(rules, -1)
	if len(patterns) != 2 || strings.Count(rules, "add_header_inherit merge;") != 2 {
		t.Fatal(rules)
	}
	immutable, static := regexp.MustCompile("(?i)"+patterns[0][1]), regexp.MustCompile("(?i)"+patterns[1][1])
	if !immutable.MatchString("/build/assets/app-BPHkboHJ.css") ||
		!immutable.MatchString("/build/assets/app-1234_abCD.js") ||
		immutable.MatchString("/build/assets/app.css") ||
		!static.MatchString("/js/filament/app.js") {
		t.Fatal(rules)
	}
	for _, path := range []string{
		"/login",
		"/api/reports/data.json",
		"/storage/upload.jpg",
		"/build/assets/image.php",
		"/images/avatar.php",
	} {
		if immutable.MatchString(path) || static.MatchString(path) {
			t.Fatal(path)
		}
	}

	f.mock("make", `[[ $* == '-j1 modules' ]]`)
	f.write("nginx-1/configure", "#!/bin/bash\nprintf '%s\\n' \"$@\" > ../args\n")
	f.must(os.Chmod(f.path("nginx-1/configure"), 0755))
	f.write("nginx-build.txt", "configure arguments: --with-cc-opt='-O2 -g' --prefix=/etc/nginx")
	f.command(0, binary, "_tool", "brotli", f.root, "1")
	f.contains(f.read("args"), "--with-cc-opt=-O2 -g\n", "--with-compat\n", "--add-dynamic-module="+f.path("module"))
	f.write("nginx-build.txt", "configure arguments: --add-module=/tmp/other")
	f.command(1, binary, "_tool", "brotli", f.root, "1")
}

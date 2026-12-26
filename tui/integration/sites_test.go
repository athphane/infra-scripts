package integration

import (
	"regexp"
	"strings"
	"testing"
)

const (
	available = "etc/nginx/sites-available/"
	enabled   = "etc/nginx/sites-enabled/"
	primary   = available + "example.com"
	pool      = "etc/php/8.4/fpm/pool.d/infra-app.conf"
)

func server(t *testing.T) *fixture {
	f := setup(t)
	f.dirs("etc/nginx/sites-available etc/nginx/sites-enabled etc/nginx/conf.d etc/nginx/snippets etc/php/8.4/fpm/pool.d etc/php/8.3/fpm/pool.d")
	for _, name := range []string{"site", "set-upload-limit", "https", "lib/nginx-sites"} {
		f.redirect(name, "/etc/ /srv/ /home/")
	}
	for _, name := range []string{
		"nginx",
		"systemctl",
		"certbot",
		"id",
		"useradd",
		"usermod",
		"install",
		"php",
		"php-fpm8.4",
		"php-fpm8.3",
	} {
		f.mock(name, `name=${0##*/}
echo "$name $*" >> "$TEST_ROOT/actions"
case "$name" in
 id) exit 1 ;;
 useradd) mkdir -p "$TEST_ROOT/home/${@: -1}" ;;
 install)
    while (( $# )); do
        case "$1" in
            -m|-o|-g) shift 2 ;;
            -d) shift ;;
            *) mkdir -p "$1"; shift ;;
        esac
    done ;;
 php) echo 8.4 ;;
 php-fpm*) if [[ $* == -i ]]; then
    [[ -z ${NO_FPM_INFO:-} ]] || exit 1
    echo 'upload_max_filesize => 8M => 8M'
    exit 0
 fi ;;
 certbot) [[ -z ${FAIL_CERTBOT:-} ]] || exit 23 ;;
esac
if [[ ${FAIL_COMMAND:-} == "$name" ]]; then
 echo called >> "$TEST_ROOT/count"
 [[ $(wc -l < "$TEST_ROOT/count") != "$FAIL_INDEX" ]] || exit 1
fi`)
	}
	f.write("actions", "")
	return f
}

func (f *fixture) vhost(domain, names string) {
	f.write(available+domain, "server {\n    listen 80;\n    server_name "+names+";\n}\n")
	f.link(f.path(available+domain), enabled+domain)
}

func (f *fixture) failAt(command, index string) {
	f.write("count", "")
	f.Setenv("FAIL_COMMAND", command)
	f.Setenv("FAIL_INDEX", index)
}

func TestSites(t *testing.T) {
	for _, kind := range []string{"php", "static", "proxy"} {
		for _, exposure := range []string{"direct", "tunnel"} {
			t.Run(kind+"-"+exposure, func(t *testing.T) {
				f := server(t)
				f.write("etc/nginx/snippets/infra-static-assets.conf", "")
				arg := "8.4"
				if kind == "proxy" {
					arg = "http://127.0.0.1:3000"
				}
				f.run(0, "site", "example.com", "app", kind, exposure, arg, "--alias", "admin.example.com", "--alias", "example.com", "--alias", "admin.example.com")
				config := f.read(primary)
				f.contains(config, "server_name example.com admin.example.com;")
				f.absent(available + "admin.example.com")
				if kind == "php" {
					f.contains(
						f.read(pool),
						"listen = /run/php/infra-app.sock",
						"php_admin_value[upload_max_filesize] = 32M",
						"php_admin_value[post_max_size] = 33M",
					)
					f.contains(config, "client_max_body_size 33m;")
				} else {
					f.contains(config, "client_max_body_size 32m;")
				}
				if kind == "proxy" {
					f.reject(config, "infra-static-assets.conf")
					f.reject(f.read("actions"), "useradd ")
				} else {
					f.contains(config, "infra-static-assets.conf")
				}
				if exposure == "direct" {
					f.contains(config, "listen 80;")
					f.run(0, "https", "example.com", "admin@example.com")
					f.contains(
						f.read("actions"),
						"--expand",
						"--cert-name example.com",
						"-d example.com",
						"-d admin.example.com",
						"enable --now certbot.timer",
					)
				} else {
					f.contains(config, "listen 127.0.0.1:8080;")
					f.run(1, "https", "example.com", "admin@example.com")
					f.reject(f.read("actions"), "certbot ")
				}
			})
		}
	}
	t.Run("uploads", testUploads)
	t.Run("bulk", testBulk)
	t.Run("aliases", testAliases)
	for _, command := range []string{"nginx", "systemctl"} {
		f := server(t)
		f.vhost("example.com", "example.com")
		old := f.read(primary)
		f.failAt(command, map[string]string{"nginx": "2", "systemctl": "1"}[command])
		f.run(1, "site", "example.com", "--alias", "admin.example.com")
		f.equal(f.read(primary), old)
		f.equal(f.read(f.one(primary+".backup.*")), old)
		f.contains(f.read("actions"), "systemctl reload nginx")
	}
}

func testUploads(t *testing.T) {
	f := server(t)
	f.run(0, "site", "example.com", "app", "php", "tunnel", "8.4")
	update := func(code int, args ...string) string {
		return f.run(code, "set-upload-limit", append([]string{"example.com"}, args...)...)
	}
	count := strings.Count(f.read("actions"), "systemctl ")
	update(0)
	if strings.Count(f.read("actions"), "systemctl ") != count {
		t.Fatal("unnecessary reload")
	}
	old := regexp.MustCompile(`(?m)^.*(upload_max_filesize|post_max_size).*\n`).ReplaceAllString(f.read(pool), "")
	original := f.read(primary)
	f.write(pool, old)
	f.write(primary, strings.ReplaceAll(original, "33m;", "32m;"))
	out := update(0)
	backup := f.one("state/upload-example.com.*")
	f.contains(out, f.path(backup))
	f.equal(f.read(backup+"/pool.conf"), old)
	f.equal(f.read(backup+"/nginx.conf"), strings.ReplaceAll(original, "33m;", "32m;"))
	f.equal(f.read(primary), original)
	update(0, "64")
	settings, config := f.read(pool), f.read(primary)
	f.contains(settings, "upload_max_filesize] = 64M", "post_max_size] = 65M")
	f.contains(config, "client_max_body_size 65m;")
	for _, pair := range [][2]string{{"nginx", "2"}, {"php-fpm8.4", "2"}, {"systemctl", "1"}, {"systemctl", "2"}} {
		f.failAt(pair[0], pair[1])
		update(1)
		f.equal(f.read(pool), settings)
		f.equal(f.read(primary), config)
	}
	f.failAt("", "")
	update(1, "0")
	f.write(strings.Replace(pool, "8.4", "8.3", 1), settings)
	update(1)
	f.vhost("static.example.com", "static.example.com")
	f.run(1, "set-upload-limit", "static.example.com")
}

func testBulk(t *testing.T) {
	f := server(t)
	f.vhost("static.example.com", "static.example.com")
	f.run(0, "set-upload-limit", "--all")
	f.reject(f.read("actions"), "systemctl ")
	for _, owner := range []string{"alpha", "beta", "gamma", "disabled"} {
		version := "8.4"
		if owner == "gamma" {
			version = "8.3"
		}
		f.run(0, "site", owner+".example.com", owner, "php", "direct", version)
	}
	f.remove(enabled + "disabled.example.com")
	f.run(0, "set-upload-limit", "alpha.example.com", "64")
	before := f.read("actions")
	out := f.run(0, "set-upload-limit", "--all", "64", "--dry-run")
	f.contains(
		out,
		"alpha.example.com already allows 64 MiB",
		"Would update beta.example.com (PHP 8.4)",
		"Would update gamma.example.com (PHP 8.3)",
		"Would update 2 of 3",
	)
	f.reject(out, "static.example.com", "disabled.example.com")
	f.contains(f.run(0, "set-upload-limit", "--dry-run", "alpha.example.com"), "Would update 1 of 1")
	f.equal(f.read("actions"), before)
	beta := strings.Replace(pool, "infra-app", "infra-beta", 1)
	original := f.read(beta)
	f.write(beta, regexp.MustCompile(`(?m)^.*upload_max_filesize.*\n`).ReplaceAllString(original, ""))
	f.contains(f.run(0, "set-upload-limit", "--all", "64", "--dry-run"), "8 MiB (inherited)")
	t.Setenv("NO_FPM_INFO", "1")
	f.contains(f.run(0, "set-upload-limit", "--all", "--dry-run"), "unknown (inherited)")
	f.write(beta, original)
	before = f.read("actions")
	f.run(0, "set-upload-limit", "--all", "64")
	f.run(0, "set-upload-limit", "--all", "64")
	actions := f.read("actions")[len(before):]
	f.contains(actions, "reload php8.3-fpm", "reload php8.4-fpm", "reload nginx")
	if strings.Count(actions, "systemctl ") != 3 {
		t.Fatal(actions)
	}
	f.failAt("systemctl", "3")
	f.run(1, "set-upload-limit", "--all")
	for _, owner := range []string{"alpha", "beta", "gamma"} {
		f.contains(f.read(available+owner+".example.com"), "client_max_body_size 65m;")
	}
	f.contains(f.read(available+"disabled.example.com"), "client_max_body_size 33m;")
	gamma := available + "gamma.example.com"
	f.write(gamma, strings.ReplaceAll(f.read(gamma), "client_max_body_size 65m;", ""))
	f.run(1, "set-upload-limit", "--all", "--dry-run")
	f.run(1, "set-upload-limit", "--all")
	f.contains(f.read(beta), "upload_max_filesize] = 64M")
}

func testAliases(t *testing.T) {
	f := server(t)
	f.vhost("example.com", "example.com www.example.com")
	f.write(primary, f.read(primary)+"server {\n    listen 443 ssl;\n    server_name example.com www.example.com; # managed by Certbot\n    ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;\n}\n")
	f.run(0, "site", "example.com", "--alias", "admin.example.com")
	config := f.read(primary)
	if strings.Count(config, "server_name example.com www.example.com admin.example.com;") != 2 {
		t.Fatal(config)
	}
	f.contains(config, "# managed by Certbot", "ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;")
	before := f.read("actions")
	f.run(0, "site", "example.com", "--alias", "admin.example.com")
	f.equal(f.read(primary), config)
	f.reject(f.read("actions")[len(before):], "systemctl ", "useradd ", "install ")
	f.run(0, "https", "example.com", "admin@example.com", "admin.example.com")
	if strings.Count(f.read("actions"), " -d ") != 3 {
		t.Fatal(f.read("actions"))
	}

	f = server(t)
	f.vhost("example.com", "example.com # primary\n    admin.example.com")
	f.vhost("other.example.com", "other.example.com")
	f.run(0, "https", "example.com", "admin@example.com", "other.example.com")
	f.contains(f.read("actions"), "-d admin.example.com", "-d other.example.com")
	f.run(1, "site", "example.com", "--alias", "alias.example.com")

	f = server(t)
	f.vhost("example.com", "example.com")
	f.vhost("other.example.com", "other.example.com admin.example.com")
	saved := f.read(primary)
	for _, alias := range []string{"admin.example.com", "*.example.com", "bad;name.com", "../example.com"} {
		f.run(1, "site", "example.com", "--alias", alias)
		f.equal(f.read(primary), saved)
	}
	f.run(1, "site", "example.com", "--alias")
	f.run(1, "https", "example.com", "admin@example.com", "missing.example.com")
	f.run(1, "https", "example.com", "admin@example.com", "*.example.com")
	f.write("etc/nginx/conf.d/other.conf", "server {\n    server_name conflict.example.com;\n}\n")
	f.run(1, "site", "new.example.com", "app", "static", "--alias", "conflict.example.com")
	f.reject(f.read("actions"), "certbot ", "useradd ", "systemctl ")
	f.write(primary, saved+"server {\n    server_name unrelated.example.com;\n}\n")
	f.run(1, "site", "example.com", "--alias", "new.example.com")

	f = server(t)
	f.vhost("example.com", "example.com")
	t.Setenv("FAIL_CERTBOT", "1")
	f.run(23, "https", "example.com", "admin@example.com")
	f.reject(f.read("actions"), "systemctl ")
	f.failAt("nginx", "1")
	f.run(1, "https", "example.com", "admin@example.com")
}

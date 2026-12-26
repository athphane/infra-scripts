package integration

import (
	"strings"
	"testing"
)

func TestDatabase(t *testing.T) {
	for _, partial := range []string{"0", "1", "unknown"} {
		for _, name := range []string{
			"app",
			"test_database",
			"app__123_", strings.Repeat("a", 27), "existing_user",
			"_app",
			"App",
			"test-db",
			"test%db",
			"test'db", strings.Repeat("a", 28), "",
		} {
			t.Run(partial+"/"+name, func(t *testing.T) {
				f := setup(t)
				f.redirect("database", "/root/")
				f.dirs("root")
				f.inject("database", "database", "[[ $# == 1 ]]")
				t.Setenv("TEST_PARTIAL_REVOKES", partial)
				if name == "existing_user" {
					t.Setenv("TEST_EXISTING_OBJECTS", "1")
				}
				valid := name == "app" || name == "app__123_" || name == "test_database" || len(name) == 27
				if !valid || partial == "unknown" && strings.Contains(name, "_") {
					f.run(-1, "database", name)
					f.absent("statements.sql")
					return
				}
				f.run(0, "database", name)
				user := name + "_user"
				f.contains(f.read("preflight.sql"), "WHERE User='"+user+"'")
				grant := name
				if partial == "0" {
					grant = strings.ReplaceAll(name, "_", "\\_")
				}
				sql := f.read("statements.sql")
				f.contains(sql, "CREATE DATABASE `"+name+"` CHARACTER SET utf8mb4;")
				for _, host := range []string{"localhost", "127.0.0.1"} {
					account := "'" + user + "'@'" + host + "'"
					f.contains(sql, "CREATE USER "+account+" IDENTIFIED BY", "GRANT ALL PRIVILEGES ON `"+grant+"`.* TO "+account+";")
				}
				cred := "root/database-" + name + ".txt"
				f.mode(cred, 0600)
				f.contains(f.read(cred), "DB_DATABASE="+name, "DB_USERNAME="+user)
			})
		}
	}
}

func installer(t *testing.T, name, scenario string) *fixture {
	f := setup(t)
	f.dirs("etc/apt/sources.list.d etc/apt/preferences.d etc/apt/keyrings usr/share/keyrings root run/systemd/system usr/sbin usr/bin")
	f.write("etc/os-release", "ID=ubuntu\nVERSION_CODENAME=noble\n")
	f.write("actions", "")
	f.redirect("install-"+name, "/etc/ /usr/sbin/ /usr/share/ /root/ /run/ /var/ /usr/bin/")
	f.inject("install-"+name, name, "[[ $# == 0 ]]")
	t.Setenv("TEST_CASE", scenario)
	return f
}

func TestMysql(t *testing.T) {
	for _, c := range strings.Fields(`
fresh upgrade unsupported old-version legacy failed-backup bad-key wrong-origin
wrong-version wrong-component
`) {
		t.Run(c, func(t *testing.T) {
			f := installer(t, "mysql", c)
			if c != "fresh" {
				f.write("usr/sbin/mysqld", "#!/bin/bash\nexit 0\n")
				f.command(0, "chmod", "+x", "usr/sbin/mysqld")
				f.write("etc/mysql/mysql.conf.d/existing.cnf", "existing config")
			}
			if c != "fresh" && c != "upgrade" {
				f.run(-1, "install-mysql")
				f.reject(f.read("actions"), "install mysql-server", "systemctl")
				if c == "bad-key" {
					f.absent("etc/apt/sources.list.d/infra-mysql.list")
				}
				return
			}
			f.run(0, "install-mysql")
			f.contains(f.read("actions"), "systemctl restart mysql")
			f.contains(f.read("etc/apt/sources.list.d/infra-mysql.list"), "noble mysql-8.4-lts", "signed-by=")
			if c == "upgrade" {
				dir := f.one("root/mysql-backup.*")
				f.equal(f.read(dir+"/all-databases.sql"), "database backup\n")
				f.mode(dir+"/all-databases.sql", 0600)
				f.equal(f.read(dir+f.root+"/etc/mysql/mysql.conf.d/existing.cnf"), "existing config")
			}
		})
	}
}

func TestNodejs(t *testing.T) {
	for i, c := range strings.Fields(`
fresh upgrade rerun future stale lag missing wrong-origin wrong-major-origin
download-failed bad-json no-stable obsolete bad-key install-failed
wrong-installed unsupported duplicate-source
`) {
		t.Run(c, func(t *testing.T) {
			f := installer(t, "nodejs", c)
			version := "26.13.0"
			releases := `[{"version":"v27.0.0-alpha.0"},{"version":"v24.22.2"},{"version":"v26.9.0"},{"version":"v26.13.0"},{"version":"v26.12.1"}]`
			switch c {
			case "future":
				version = "28.0.0"
				releases = `[{"version":"v28.0.0"},{"version":"v26.13.0"}]`
			case "bad-json":
				releases = "invalid"
			case "no-stable":
				releases = `[{"version":"v27.0.0-rc.1"}]`
			case "obsolete":
				releases = `[{"version":"v18.19.1"}]`
			case "duplicate-source":
				f.write("etc/apt/sources.list.d/nodesource.list", "deb https://deb.nodesource.com/node_18.x nodistro main\n")
			case "rerun", "upgrade":
				for _, name := range []string{"node", "npm"} {
					f.write("usr/bin/"+name, "#!/bin/bash\necho v18.19.1\n")
					f.command(0, "chmod", "+x", "usr/bin/"+name)
				}
				if c == "rerun" {
					f.write("etc/apt/sources.list.d/infra-nodejs.sources", "Types: deb\nURIs: https://deb.nodesource.com/node_24.x\n")
				}
			}
			f.write("releases.json", releases)
			t.Setenv("TEST_VERSION", version)
			if i >= 4 {
				f.run(-1, "install-nodejs")
				if c != "install-failed" && c != "wrong-installed" {
					f.reject(f.read("actions"), "apt ")
				}
				return
			}
			out := f.run(0, "install-nodejs")
			f.contains(out, "v"+version, "11.20.0")
			f.contains(f.read("actions"), "bootstrap ca-certificates curl gnupg jq", "nodejs="+version+"-1nodesource1 libnode-dev-")
			f.contains(
				f.read("etc/apt/sources.list.d/infra-nodejs.sources"),
				"Architectures: arm64",
				"Signed-By:",
				"node_"+version[:2]+".x",
			)
		})
	}
}

func TestNginx(t *testing.T) {
	for i, c := range strings.Fields(`
fresh existing existing-default managed-default managed-brotli named-default
custom-default-link default-symlink dangling-default-link regular-default-link
modules bad-key wrong-origin invalid-config invalid-after-install
failed-brotli-build
`) {
		t.Run(c, func(t *testing.T) {
			f := installer(t, "nginx", c)
			f.write("usr/sbin/nginx", `#!/bin/bash
echo "nginx $*" >> "$TEST_ROOT/actions"
if [[ $TEST_CASE == invalid* && $1 == -t ]]; then exit 1; fi`)
			f.command(0, "chmod", "+x", "usr/sbin/nginx")
			f.write("scripts/install-nginx-brotli.sh", `echo brotli-build >> "$TEST_ROOT/actions"
[[ $TEST_CASE != failed-brotli-build ]] || exit 17
touch "$2/infra-nginx-brotli.deb"`)
			const main = "etc/nginx/nginx.conf"
			const def = "etc/nginx/sites-available/default"
			const link = "etc/nginx/sites-enabled/default"
			original := "user www-data;\nhttp {\n include " + f.root + "/etc/nginx/sites-enabled/*;\n}\n"
			if i > 0 && i < 10 || c == "invalid-config" {
				f.dirs("etc/nginx/sites-enabled")
				f.write(main, original)
				f.write("etc/nginx/sites-available/example.com", "site config")
				f.link("../sites-available/example.com", "etc/nginx/sites-enabled/example.com")
			}
			switch c {
			case "existing-default", "managed-default", "named-default":
				name := "_"
				if c == "named-default" {
					name = "example.com"
				}
				content := "server {\n    listen 80 default_server;\n    server_name " + name + ";\n    root /var/www/html;\n}\n"
				if c == "managed-default" {
					content = "server {\n    listen 80 default_server;\n    server_name _;\n    return 444;\n}\nserver {\n    listen 443 ssl default_server;\n    server_name _;\n    ssl_reject_handshake on;\n}\n"
				}
				f.write(def, content)
				f.link("../sites-available/default", link)
			case "default-symlink":
				f.link("example.com", def)
				f.link("../sites-available/default", link)
			case "custom-default-link":
				f.link("../sites-available/example.com", link)
			case "dangling-default-link":
				f.link("../sites-available/missing", link)
			case "regular-default-link":
				f.write(link, "custom configuration")
			}
			if i >= 5 {
				f.run(-1, "install-nginx")
				f.reject(f.read("actions"), "systemctl")
				if c != "invalid-after-install" {
					f.reject(f.read("actions"), "install nginx")
				}
				if i < 10 {
					f.reject(f.read("actions"), "refresh")
				}
				return
			}
			f.run(0, "install-nginx")
			f.contains(f.read("actions"), "systemctl restart nginx", "systemctl is-active --quiet nginx")
			if c == "managed-brotli" {
				f.contains(f.read("actions"), "brotli-build", "infra-nginx-brotli.deb")
			}
			if i > 0 {
				f.equal(f.read(main), original)
				f.equal(f.read("etc/nginx/sites-enabled/example.com"), "site config")
			}
			f.contains(
				f.read(link),
				"listen [::]:80 default_server;",
				"listen 443 ssl default_server;",
				"listen [::]:443 ssl default_server;",
				"ssl_reject_handshake on;",
				"return 444;",
			)
			f.mode(def, 0644)
			if c == "existing-default" {
				f.run(0, "install-nginx")
			}
		})
	}
}

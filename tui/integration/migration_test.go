package integration

import (
	"archive/tar"
	"compress/gzip"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const sourceEnv = `# Preserve settings and quoting
APP_KEY="base64:original-secret"
APP_URL=https://example.com
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=old_app
DB_USERNAME=old_login
DB_PASSWORD="old-password"
MAIL_PASSWORD="shared-mail-secret"
APP_MAINTENANCE_DRIVER=file
`

func TestMigrateLaravel(t *testing.T) {
	f := setup(t)
	f.dirs("root etc/nginx")
	f.edit(
		"migrate-laravel",
		"[[ -t 0 ]]",
		"true",
		"--chown=root:root",
		"",
		"PATH=/usr/local/bin:/usr/bin:/bin",
		"PATH="+os.Getenv("PATH"),
	)
	f.redirect("migrate-laravel", "/srv/www/ /etc/nginx/ /root/database-")
	for _, name := range strings.Fields(`
vendor/autoload.php public/index.php artisan composer.json public/build/manifest.json
storage/app/public/upload.txt storage/logs/laravel.log bootstrap/cache/config.php
storage/framework/down tmp/private logs/private public/hot compose.yaml
`) {
		f.write("old/"+name, "fixture")
	}
	f.write("old/.env", sourceEnv)
	f.link(f.path("old/storage/app/public"), "old/public/storage")
	f.mock("mysql", `case "$*" in
 *@@port*) echo 3306 ;;
 *VERSION*) echo 8.4.13 ;;
 *) cat >/dev/null; if [[ -e $TEST_ROOT/existing-db ]]; then echo 1; else echo 0; fi ;;
esac`)
	for _, name := range strings.Fields("mysqldump mysqlcheck nginx chown composer php-fpm8.4 php") {
		f.mock(name, ":")
	}
	f.mock("id", "exit 1")
	f.mock("getent", `echo "app:x:1001:1001::$TEST_ROOT/home:/bin/bash"`)
	f.mock("runuser", `echo "$*" >> "$TEST_ROOT/events"
[[ $2 == app ]]
shift 3
exec "$@"`)
	f.mock("install", `if [[ $1 == -d ]]; then
 [[ $* == *"-o app -g app"* ]]
 echo "$*" >> "$TEST_ROOT/dirs"
fi
`+f.data("install.bash"))
	f.mock("php8.4", `if [[ -e $HOME/../fail-platform && $* == *check-platform-reqs* ]]; then exit 19; fi`)
	f.mock("curl", `if [[ $* == *" -w "* ]]; then
 if [[ -f $TEST_ROOT/fail-http ]]; then echo 500
 elif [[ $* == *" -b "* ]]; then echo 200
 else echo 503
 fi
fi`)
	f.write("scripts/site.sh", `echo "site $*" >> "$TEST_ROOT/provision"
mkdir -p "$TEST_ROOT/srv/www/$1"/{public,tmp/sessions,logs}`)
	f.write("scripts/database.sh", `echo database >> "$TEST_ROOT/provision"
cat > "$TEST_ROOT/root/database-$1.txt" <<ENV
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=$1
DB_USERNAME=${1}_user
DB_PASSWORD=new-secret-password
ENV`)
	f.write("scripts/mysql-backup.sh", `set -eu
if [[ $1 == backup ]]; then
 echo 'CREATE TABLE example (id INT);' | gzip > "$3"
else
 read -r answer
 [[ $answer == "$2" && $(gzip -dc "$3") == "CREATE TABLE"* ]]
fi`)
	f.input = "old_app\n"
	export := func(code int, dst string) {
		f.run(code, "migrate-laravel", "export", f.path("old"), f.path(dst), "8.4")
	}
	restore := func(code int, host, bundle string) string {
		return f.run(code, "migrate-laravel", "import", host, "app", f.path(bundle), "--alias", "admin.example.com")
	}
	export(1, "old/bundle")
	export(0, "bundle")
	export(1, "bundle")
	f.mode("bundle", 0700)
	f.equal(f.read("old/.env"), sourceEnv)
	f.contains(f.command(0, binary, "_tool", "migration", "verify", f.path("bundle")), "old_app 8.4 example.com")
	contents := f.command(0, "tar", "-tvzf", "bundle/files.tar.gz")
	f.contains(contents, "public/storage -> ../storage/app/public")
	f.reject(contents, "storage/framework/", "bootstrap/cache/", "public/hot", "./.env")
	f.write("bundle/source.env", "damaged")
	restore(1, "example.com", "bundle")
	f.write("bundle/source.env", sourceEnv)
	for _, invalid := range []string{
		strings.ReplaceAll(sourceEnv, "127.0.0.1", "remote.example.com"),
		strings.ReplaceAll(sourceEnv, "mysql", "sqlite"),
		strings.ReplaceAll(sourceEnv, "base64:original-secret", ""),
		strings.ReplaceAll(sourceEnv, "old_app", "mysql"),
		sourceEnv + "DB_URL=mysql://remote\n", sourceEnv + "APP_KEY=duplicate\n", sourceEnv + "CERTIFICATE=\"multiline\nvalue\"\n",
	} {
		f.write("invalid.env", invalid)
		f.command(1, binary, "_tool", "migration", "source", f.path("invalid.env"))
	}
	f.must(os.CopyFS(f.path("bad"), os.DirFS(f.path("bundle"))))
	seal := func() {
		f.remove("bad/manifest.json")
		f.command(0, binary, "_tool", "migration", "seal", f.path("bad"), "8.4", "8.4.13", "x86_64")
		restore(1, "example.com", "bad")
		f.absent("provision")
	}
	f.write("bad/database.sql.gz", "not gzip")
	seal()
	f.write("bad/database.sql.gz", f.read("bundle/database.sql.gz"))
	for _, extra := range [][]tar.Header{
		{{Name: "../escaped"}},
		{{Name: "malicious", Typeflag: tar.TypeSymlink, Linkname: "public"}, {Name: "malicious/child"}},
		{{Name: "malicious", Typeflag: tar.TypeSymlink, Linkname: "."}, {Name: "escape", Typeflag: tar.TypeSymlink, Linkname: "malicious/.."}},
		{{Name: "hardlink", Typeflag: tar.TypeLink, Linkname: "../escaped"}},
		{{Name: "storage/framework/down"}}, {{Name: "privileged", Mode: 04755}},
	} {
		file, err := os.Create(f.path("bad/files.tar.gz"))
		f.must(err)
		gz := gzip.NewWriter(file)
		archive := tar.NewWriter(gz)
		for _, name := range strings.Fields("artisan composer.json vendor/autoload.php public/index.php") {
			f.must(archive.WriteHeader(&tar.Header{Name: name}))
		}
		for _, h := range extra {
			f.must(archive.WriteHeader(&h))
		}
		f.must(archive.Close())
		f.must(gz.Close())
		f.must(file.Close())
		seal()
	}
	f.write("existing-db", "")
	restore(1, "example.com", "bundle")
	f.remove("existing-db")
	restore(1, "different.example.com", "bundle")
	f.absent("provision")

	out := restore(0, "example.com", "bundle")
	base := "srv/www/example.com"
	env := f.read(base + "/.env")
	f.contains(env, `APP_KEY="base64:original-secret"`, `MAIL_PASSWORD="shared-mail-secret"`, "DB_PASSWORD=new-secret-password")
	f.reject(env, "old-password", "old_login")
	f.mode(base+"/.env", 0600)
	f.mode(base, 0750)
	f.read(base + "/storage/framework/down")
	resolved, err := filepath.EvalSymlinks(f.path(base + "/public/storage"))
	f.must(err)
	f.equal(resolved, f.path(base+"/storage/app/public"))
	f.contains(f.read("dirs"), f.path(base+"/storage")+" "+f.path(base+"/storage/framework"))
	f.contains(f.read("provision"), "--alias admin.example.com")
	f.contains(out, "Container configuration needs separate migration/review")
	f.reject(out, "original-secret", "new-secret-password")
	f.contains(f.read("events"), "tar -xzf")
	f.reject(f.read("events"), "key:generate", "artisan up ", "artisan migrate ")
	saved := f.read("provision")
	restore(1, "example.com", "bundle")
	f.equal(f.read("provision"), saved)
	for _, failure := range []struct {
		name string
		code int
	}{{"fail-platform", 19}, {"fail-http", 1}} {
		f.must(os.RemoveAll(f.path(base)))
		f.remove("root/database-old_app.txt")
		f.write(failure.name, "")
		restore(failure.code, "example.com", "bundle")
		f.read(base + "/storage/framework/down")
		f.remove(failure.name)
	}
	f.link("/etc/passwd", "old/outside")
	export(1, "failed-export")
	f.absent("failed-export")
	f.dirs("staged external")
	f.link(f.path("external"), "staged/public")
	f.command(1, binary, "_tool", "migration", "storage-link", f.path("staged"))
	f.absent("external/storage")
}

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func fixture(t *testing.T, dir, name, text string) string {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func mockTool(t *testing.T, dir, name, body string) {
	t.Helper()
	file := fixture(t, dir, name, "#!/bin/sh\n"+body+"\n")
	if err := os.Chmod(file, 0700); err != nil {
		t.Fatal(err)
	}
}

func TestDiscover(t *testing.T) {
	root := t.TempDir()
	conf := fixture(t, root, "etc/nginx/sites-available/example.com", `
 server {
 server_name example.com
 www.example.com; # alias
 root /srv/www/example.com/public;
 location ~ \.php$ {fastcgi_pass unix:/run/php/infra-app.sock;}
 ssl_certificate /etc/missing;
 }
 server { server_name example.com www.example.com; return 404; }`)
	fixture(t, root, "etc/nginx/sites-enabled/api.example.com", "server_name api.example.com; listen 127.0.0.1:8080; proxy_pass http://127.0.0.1:3000;")
	fixture(t, root, "etc/nginx/sites-enabled/docs.example.com", "server_name docs.example.com; root /srv/www/docs.example.com/public; # fastcgi_pass unix:/run/php/infra-app.sock;")
	fixture(t, root, "etc/nginx/sites-enabled/other.example.com", "server_name other.example.com; root /var/www/custom;")
	if err := os.Symlink(conf, filepath.Join(root, "etc/nginx/sites-enabled/example.com")); err != nil {
		t.Fatal(err)
	}
	fixture(t, root, "srv/www/example.com/artisan", "")
	fixture(t, root, "srv/www/example.com/composer.json", "{}")
	const listen = "listen = /run/php/infra-app.sock"
	fixture(t, root, "etc/php/8.4/fpm/pool.d/infra-app.conf", listen)
	sites := discover(root)
	if len(sites) != 3 {
		t.Fatalf("sites: %+v", sites)
	}
	proxy, static, php := sites[0], sites[1], sites[2]
	if proxy.Type != "proxy" || proxy.Certificate != "external" || static.Type != "static" {
		t.Fatal(sites)
	}
	if !php.Laravel || php.PHP != "8.4" || php.User != "app" || php.Certificate != "unknown" || !slices.Equal(php.Aliases, []string{"www.example.com"}) {
		t.Fatal(php)
	}
	if len(filterSites(sites, "www.example.com")) != 1 {
		t.Fatal("alias lookup failed")
	}
	fixture(t, root, "etc/php/8.3/fpm/pool.d/infra-app.conf", listen)
	if poolVersion(root, "app") != "" {
		t.Fatal("accepted ambiguous pool")
	}
	fixture(t, root, "proc/net/unix", "0: 0 0 00010000 0 0 0 /run/php/infra-app.sock")
	fixture(t, root, "proc/net/tcp", "0: 0100007F:0BB8 0 0A")
	attachBackends(root, sites)
	if sites[0].Backend != "listening" || sites[2].Backend != "listening" || sites[1].Backend != "—" {
		t.Fatal(sites)
	}
}

func TestWorkers(t *testing.T) {
	root := t.TempDir()
	t.Setenv("PATH", root)
	const group = "infra-laravel-app-default"
	const config = `# Managed by infra-scripts laravel-worker: app/default
[program:infra-laravel-app-default]
user=app
numprocs=2
directory=/srv/www/example.com
command=/usr/bin/php8.4 /srv/www/example.com/artisan queue:work redis --queue=high,default`
	path := fixture(t, root, "etc/supervisor/conf.d/"+group+".conf", config)
	s := site{Type: "php", User: "app", Path: "/srv/www/example.com"}
	mockTool(t, root, "supervisorctl", `echo 'infra-laravel-app-default:infra-laravel-app-default_00 RUNNING pid 123, uptime 1 day, 0:12:34'
echo 'infra-laravel-app-default:infra-laravel-app-default_01 FATAL private error'
exit 3`)
	sites := []site{s}
	attachWorkers(context.Background(), root, sites)
	if sites[0].workers() != "! 1/2" {
		t.Fatal(sites)
	}
	g := sites[0].Workers[0]
	if g.Queue != "high,default" || len(g.Processes) != 2 || !strings.Contains(g.Processes[0], "pid 123") || strings.Contains(g.Processes[1], "private") {
		t.Fatal(g)
	}
	mockTool(t, root, "supervisorctl", "exit 1")
	sites = []site{s}
	attachWorkers(context.Background(), root, sites)
	if sites[0].workers() != "unknown" || sites[0].Workers[0].Running != nil {
		t.Fatal(sites)
	}
	for _, invalid := range []string{"numprocs=-1", "command=invalid", "numprocs=0"} {
		fixture(t, root, "etc/supervisor/conf.d/"+group+".conf", config+"\n"+invalid)
		if _, err := readGroup(path, s, "default"); err == nil {
			t.Fatal(invalid)
		}
	}
}

func TestScheduler(t *testing.T) {
	s := site{User: "app", Path: "/srv/www/example.com", PHP: "8.4", Laravel: true}
	entry := "* * * * * cd '/srv/www/example.com' && /usr/bin/php8.4 artisan schedule:run >> /dev/null 2>&1"
	block := beginCron + "\n" + entry + "\n" + endCron + "\n"
	for table, want := range map[string]string{
		block: "Configured · cron inactive", block + block: "Check crontab", block + entry: "Check crontab",
		strings.ReplaceAll(block, "8.4", "8.3"): "Check crontab", entry: "Unmanaged", "# schedule:work": "No user entry",
	} {
		if got := scheduler(&s, table, "inactive"); got != want {
			t.Fatalf("%s: %s", table, got)
		}
	}
	tracked := entry + `; result=$?; /usr/bin/logger -t infra-scheduler -- "/srv/www/example.com exit=$result"; exit "$result"`
	scheduler(&s, strings.Replace(block, entry, tracked, 1), "active")
	if !s.History {
		t.Fatal("tracking not detected")
	}
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	for message, want := range map[string]string{"no crontab for app": "No user entry", "permission denied": "Unknown"} {
		mockTool(t, dir, "crontab", "echo '"+message+"' >&2; exit 1")
		sites := []site{s}
		attachSchedules(context.Background(), sites)
		if sites[0].Scheduler != want {
			t.Fatal(sites)
		}
	}
}

func TestInstalledScheduler(t *testing.T) {
	path := os.Getenv("INFRA_TEST_CRONTAB")
	if path == "" {
		t.Skip("run by tests/laravel-scheduler.sh")
	}
	s := site{Path: os.Getenv("INFRA_TEST_APP"), PHP: "8.4"}
	if scheduler(&s, fileText(path), "active") != "Configured · cron active" || !s.History {
		t.Fatal("unrecognized generated scheduler")
	}
}

func TestBackupMarker(t *testing.T) {
	dir := t.TempDir()
	now := time.Date(2026, 1, 3, 0, 0, 0, 0, time.UTC)
	fixture(t, dir, "mysql-backup-app.last", "2026-01-01T00:00:00Z")
	for _, action := range []string{"restore", "backup"} {
		fixture(t, dir, "runs/mysql-backup-app.json", fmt.Sprintf(`{"options":["action=%s"],"result":"failed"}`, action))
		status := backupStatus(dir, "mysql-backup-app", now)
		if !strings.Contains(status, "48.0h ago") || strings.Contains(status, "failed") != (action == "backup") {
			t.Fatal(status)
		}
	}
}

func TestBaseline(t *testing.T) {
	root := t.TempDir()
	path := fixture(t, root, "etc/nginx/sites-available/example.com", "secret-value")
	link := filepath.Join(root, "etc/nginx/sites-enabled/example.com")
	if err := os.MkdirAll(filepath.Dir(link), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	fixture(t, root, "var/spool/cron/crontabs/admin", "unmanaged")
	data, err := snapshot(root)
	if err != nil || len(data) != 1 {
		t.Fatal(data, err)
	}
	if err = saveBaseline(root, data); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(fileText(filepath.Join(root, baseline)), "secret-value") {
		t.Fatal("stored content")
	}
	fixture(t, root, "etc/nginx/sites-available/example.com", "changed")
	current, err := snapshot(root)
	if err != nil {
		t.Fatal(err)
	}
	diff, err := compare(root, current)
	if err != nil || !strings.HasPrefix(diff, "Changed") {
		t.Fatal(diff, err)
	}
	if err = os.Chmod(root, 0777); err != nil {
		t.Fatal(err)
	}
	if saveBaseline(root, data) == nil {
		t.Fatal("accepted writable directory")
	}
}

func TestLogLimitsAndIdentity(t *testing.T) {
	dir := t.TempDir()
	path := fixture(t, dir, "app.log", strings.Repeat("line\n", 500))
	if strings.Count(logTail(path), "line\n") != 199 {
		t.Fatal("tail length")
	}
	if err := os.Symlink(path, path+".link"); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(logTail(path+".link"), "line") {
		t.Fatal("followed log symlink")
	}
	cmd := exec.Command("true")
	if asOwner(cmd, "root") == nil {
		t.Fatal("accepted root")
	}
	if err := asOwner(cmd, "nobody"); err != nil {
		t.Fatal(err)
	}
	cred := cmd.SysProcAttr.Credential
	if cred.Uid == 0 || cred.Gid == 0 || len(cred.Groups) != 0 || strings.Contains(strings.Join(cmd.Env, " "), "SSH_AUTH_SOCK") {
		t.Fatal(cmd.Env)
	}
}

func TestSchema(t *testing.T) {
	data := sample().data
	raw, err := json.Marshal(data)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"resources", "load", "cpu_percent", "memory_total", "services", "sites", "workers_error", "history_enabled", "aliases"} {
		if !strings.Contains(string(raw), `"`+key+`":`) {
			t.Fatal(key)
		}
	}
	for _, kind := range []string{"site", "workers", "inventory", "services", "sites", "schedules"} {
		if report(data, kind, false) == "" {
			t.Fatal(kind)
		}
	}
}

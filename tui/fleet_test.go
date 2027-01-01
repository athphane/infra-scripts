package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestRegistry(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", dir)
	entry := server{Name: "web", Group: "prod", SSH: "admin@example.com"}
	if err := editServer(entry, false); err != nil {
		t.Fatal(err)
	}
	if editServer(entry, false) == nil {
		t.Fatal("duplicate registration")
	}
	path, _ := registryPath()
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatal(info, err)
	}
	entries, err := loadRegistry()
	if err != nil || entries["web"] != entry || len(entries.list("", "other")) != 0 {
		t.Fatal(entries, err)
	}
	if err = editServer(entry, true); err != nil {
		t.Fatal(err)
	}
	for _, host := range []string{"-oOption", "bad host", "a;other", "web\nQuit", "@example.com"} {
		entry.SSH = host
		if editServer(entry, false) == nil {
			t.Fatal(host)
		}
	}
	for _, raw := range []string{"null", "[]", "{}{}",
		`{"web":{"ssh":"-t","group":"prod"}}`, `{"web":{"ssh":"web","group":"prod","extra":"value"}}`} {
		fixture(t, dir, "infra/servers.json", raw)
		if _, err := loadRegistry(); err == nil {
			t.Fatal(raw)
		}
	}
}

func TestRemoteReports(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	t.Setenv("XDG_CONFIG_HOME", dir)
	s := server{Name: "web", SSH: "web-a", Group: "prod"}
	if err := editServer(s, false); err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(sample().data)
	mockTool(t, dir, "ssh", `[ "$*" = "-nT -oBatchMode=yes -oConnectTimeout=5 -oStrictHostKeyChecking=yes -- web-a sudo -n /usr/local/bin/infra inventory --json" ] || exit 9
echo '`+string(raw)+`'`)
	data, err := fetch(context.Background(), "web")
	if err != nil || len(data.Sites) != 1 {
		t.Fatal(data, err)
	}
	for _, kind := range []string{"workers", "sites", "schedules", "services", "overview", "find"} {
		check := checkServer(s, kind, "www.example.com")
		if !check.matched || check.err != nil {
			t.Fatal(kind, check)
		}
	}
	if checkServer(s, "find", "missing.example.com").matched {
		t.Fatal("unexpected match")
	}
	if fleetReport([]server{s, {SSH: "web-b"}}, "sites", "", false) == nil {
		t.Fatal("partial report succeeded")
	}
	mockTool(t, dir, "ssh", "echo invalid")
	for _, kind := range []string{"sites", "versions", "update", "drift"} {
		if checkServer(s, kind, "").err == nil {
			t.Fatal(kind)
		}
	}
	mockTool(t, dir, "ssh", `printf 'MYSQL BACKUPS\nCONFIGURATION\nChanged  example.conf\n'`)
	if checkServer(s, "drift", "").message != "Changed  example.conf" {
		t.Fatal("incorrect configuration section")
	}
}

func TestOperations(t *testing.T) {
	for _, valid := range []string{"switch-php example.com", "deploy example.com", "worker-restart example.com mail", "doctor", "create-database", "scheduler example.com", "https www.example.com", "worker-add example.com"} {
		if err := validateOperation(strings.Fields(valid)); err != nil {
			t.Fatal(valid, err)
		}
	}
	for _, invalid := range []string{"unknown", "deploy", "worker-start example.com", "worker-stop example.com x;id", "doctor example.com", "https -a.com", "deploy example.com extra", "deploy bad..com"} {
		if validateOperation(strings.Fields(invalid)) == nil {
			t.Fatal(invalid)
		}
	}
	s := site{Domain: "example.com", User: "app", PHP: "8.4", Laravel: true, Path: "/srv/www/example.com", Exposure: "direct", Workers: []worker{{Name: "mail", Program: "infra-laravel-app-mail"}}}
	if !slices.Contains(siteActions(s), "Switch PHP version") {
		t.Fatal(siteActions(s))
	}
	op, err := prepare(s, "Configure scheduler", "")
	if err != nil || !slices.Equal(op.args, []string{"laravel-scheduler.sh", "app", s.Path, "8.4"}) {
		t.Fatal(op, err)
	}
	for _, verb := range []string{"start", "stop", "restart"} {
		op, err = prepare(s, verb, "mail")
		if err != nil || !slices.Equal(op.args[3:], []string{verb, "infra-laravel-app-mail:*"}) {
			t.Fatal(op, err)
		}
		if _, err = prepare(s, verb, "other"); err == nil {
			t.Fatal("unknown group")
		}
	}
	s.Exposure = "tunnel"
	s.PHP = ""
	if !slices.Equal(siteActions(s), []string{"Control worker group"}) {
		t.Fatal(siteActions(s))
	}
}

func TestScopeValidation(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	for _, args := range []string{"update", "update --all --server web", "update --all=false", "update --group=", "servers --json add web web-a", "sites --all --group web", "inventory --server web", "remote web doctor example.com"} {
		cmd := rootCommand()
		cmd.SetArgs(strings.Fields(args))
		if err := cmd.Execute(); err == nil {
			t.Fatal(args)
		}
	}
}

func runGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-c", "user.name=Admin", "-c", "user.email=admin@example.com", "-c", "commit.gpgsign=false"}, args...)...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatal(err, string(out))
	}
	return strings.TrimSpace(string(out))
}

func TestFleetCheckout(t *testing.T) {
	root := t.TempDir()
	cache, err := os.UserCacheDir()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("GOCACHE", filepath.Join(cache, "go-build"))
	t.Setenv("HOME", root)
	origin := filepath.Join(root, "origin")
	serverDir := filepath.Join(root, "server")
	runGit(t, root, "init", "-q", "-b", "main", origin)
	script := fixture(t, origin, "scripts/infra.sh", "#!/bin/bash\n")
	if err := os.Chmod(script, 0755); err != nil {
		t.Fatal(err)
	}
	commit := func() string {
		runGit(t, origin, "add", ".")
		runGit(t, origin, "commit", "-qm", "Update")
		return runGit(t, origin, "rev-parse", "HEAD")
	}
	before := commit()
	runGit(t, root, "clone", "-q", origin, serverDir)
	fixture(t, origin, "tui/go.mod", "module example.com/test\n\ngo 1.22\n")
	fixture(t, origin, "tui/main.go", "broken")
	broken := commit()
	scriptText := strings.ReplaceAll(checkoutScript, "/usr/local/bin/infra", filepath.Join(serverDir, "scripts/infra.sh"))
	invoke := func(args ...string) (string, error) {
		cmd := exec.Command("bash", append([]string{"-c", scriptText, "infra"}, args...)...)
		data, err := cmd.CombinedOutput()
		return strings.TrimSpace(string(data)), err
	}
	if out, err := invoke(); err != nil || !slices.Equal(strings.Fields(out), []string{before, broken}) {
		t.Fatal(out, err)
	}
	if out, err := invoke(before, broken); err == nil || runGit(t, serverDir, "rev-parse", "HEAD") != before {
		t.Fatal("failed build moved checkout", out)
	}
	fixture(t, origin, "tui/main.go", "package main\nfunc main(){}\n")
	target := commit()
	if out, err := invoke(before, broken); err == nil || !strings.Contains(out, "Origin changed") {
		t.Fatal(out, err)
	}
	dirty := fixture(t, serverDir, "untracked", "")
	if _, err := invoke(); err == nil {
		t.Fatal("accepted dirty checkout")
	}
	if err := os.Remove(dirty); err != nil {
		t.Fatal(err)
	}
	if out, err := invoke(before, target); err != nil || !strings.HasSuffix(out, target) {
		t.Fatal(out, err)
	}
	if !regular(filepath.Join(serverDir, "tui/infra-tui")) {
		t.Fatal("missing new build")
	}
}

func TestUpload(t *testing.T) {
	root := t.TempDir()
	cmd := exec.Command("bash", "-c", uploadScript)
	cmd.Env = append(os.Environ(), "HOME="+root)
	cmd.Stdin = strings.NewReader("fixture")
	out, err := cmd.Output()
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, strings.TrimSpace(string(out)), "main.bundle")
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 || fileText(path) != "fixture" {
		t.Fatal(path, err)
	}
	if _, err = exec.Command("bash", "-n", "-c", bootstrapScript).CombinedOutput(); err != nil {
		t.Fatal(err)
	}
}

func TestPHPAlternatives(t *testing.T) {
	root := t.TempDir()
	for _, version := range []string{"8.3", "8.4", "8.5", "invalid"} {
		for _, file := range []string{"etc/php/" + version + "/fpm/php.ini", "usr/bin/php" + version, "usr/sbin/php-fpm" + version} {
			path := filepath.Join(root, file)
			if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, nil, 0755); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := os.Remove(filepath.Join(root, "usr/bin/php8.3")); err != nil {
		t.Fatal(err)
	}
	if got := phpAlternatives(root, "8.4"); !slices.Equal(got, []string{"8.5"}) {
		t.Fatal(got)
	}
}

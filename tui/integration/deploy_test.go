package integration

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
)

func TestDeployLaravel(t *testing.T) {
	node, err := exec.Command("node", "-p", "process.execPath").Output()
	if err != nil {
		t.Fatal("deployment tests require Node.js:", err)
	}
	f := setup(t)
	f.link(strings.TrimSpace(string(node)), "bin/node")
	f.edit("deploy-laravel", "php_binary=/usr/bin/php$version", "php_binary=$FIXTURE_BIN/php$version")
	f.redirect("deploy-laravel", "/etc/php /etc/supervisor /proc/[")
	f.edit("deploy-laravel", "agent=infra-nightwatch-$(id -un)", "agent=infra-nightwatch-site",
		"kill -TERM", `echo > "$TEST_ROOT/signalled"`)
	f.edit("deploy-laravel", "owner=$(id -un)", "owner=site")
	app := f.path("app")
	if os.Geteuid() == 0 {
		f.contains(f.run(1, "deploy-laravel", app, "main", "8.4"), "non-root site owner")
		f.edit("deploy-laravel", "[[ $EUID != 0 ]]", "true")
	}
	t.Setenv("XDG_CONFIG_HOME", f.root)
	t.Setenv("DEPLOY_REPORT_CONFIG", "")
	t.Setenv("DEPLOY_COMMIT_SHA", "")
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_AUTHOR_NAME", "Admin")
	t.Setenv("GIT_COMMITTER_NAME", "Admin")
	t.Setenv("GIT_AUTHOR_EMAIL", "admin@example.com")
	t.Setenv("GIT_COMMITTER_EMAIL", "admin@example.com")
	git := func(dir string, args ...string) string {
		return strings.TrimSpace(f.command(0, "git", append([]string{"-C", dir}, args...)...))
	}
	git(".", "init", "--bare", "-q", "-b", "main", "origin.git")
	git(".", "init", "-q", "-b", "main", "writer")
	pkg := `{"scripts":{"build":"vite build"}}`
	for _, name := range strings.Fields("artisan composer.json composer.lock package-lock.json") {
		f.write("writer/"+name, "{}\n")
	}
	f.write("writer/package.json", pkg)
	f.write("writer/.gitignore", ".env\nvendor/\nnode_modules/\npublic/build/\n")
	git("writer", "remote", "add", "origin", f.path("origin.git"))
	publish := func(name, content string) string {
		f.write("writer/"+name, content)
		git("writer", "add", "-f", ".")
		git("writer", "commit", "-qm", "Update "+name)
		git("writer", "push", "-q", "origin", "main")
		return git("writer", "rev-parse", "HEAD")
	}
	publish("version.txt", "first")
	git(".", "clone", "-q", "origin.git", "app")
	const dotenv = "APP_KEY=preserve-this-key\n"
	f.write("app/.env", dotenv)
	f.mock("composer", "exit 98")
	for _, name := range []string{"npm", "php8.4", "php8.5"} {
		f.mock(name, `[[ $PWD == "$TEST_ROOT/app" ]]
shim=$(command -v php)
echo "$shim" > "$TEST_ROOT/shim"
readlink "$shim" >> "$TEST_ROOT/targets"
echo "$*" >> "$TEST_ROOT/args"
case ${0##*/} in
 npm) stage="npm $*" ;;
 *) if [[ $1 == artisan ]]; then stage=$2; else stage=composer; fi ;;
esac
echo "$stage" >> "$TEST_ROOT/events"
[[ "$stage" != "${FAIL_STAGE:-}" ]] || exit 23`)
	}
	run := func(code int, args ...string) string {
		f.write("events", "")
		f.write("targets", "")
		if len(args) == 0 {
			args = []string{app, "main", "8.4"}
		}
		out := f.run(code, "deploy-laravel", args...)
		f.equal(f.read("app/.env"), dotenv)
		f.mode("app/.env", 0600)
		if f.read("events") != "" {
			dir := filepath.Dir(strings.TrimSpace(f.read("shim")))
			if _, err := os.Stat(dir); !os.IsNotExist(err) {
				t.Fatal("PHP shim remains", dir)
			}
		}
		return out
	}
	for _, args := range [][]string{
		{app},
		{app, "main", "8.4", "--unknown"},
		{app, "main", "8.4", "--queue-restart", "--horizon-terminate"},
		{"relative", "main", "8.4"},
		{app, "bad..branch", "8.4"},
		{app, "main", "8.4;echo"},
		{app, "main", "9.9"},
		{app, "staging", "8.4"},
		{f.root, "main", "8.4"},
	} {
		run(1, args...)
		f.equal(f.read("events"), "")
	}
	f.remove("app/.env")
	f.contains(f.run(1, "deploy-laravel", app, "main", "8.4"), "existing Laravel app")
	f.write("app/.env", dotenv)
	deployed := publish("version.txt", "second")
	f.contains(run(0), deployed)
	f.equal(git("app", "rev-parse", "HEAD"), deployed)
	const defaultStages = "composer\nnpm ci --include=dev\nnpm run build\noptimize\n"
	f.equal(f.read("events"), defaultStages)
	f.contains(f.read("args"), "install --no-dev --no-interaction --prefer-dist --optimize-autoloader")
	f.equal(f.read("targets"), strings.Repeat(f.path("bin/php8.4")+"\n", 4))
	f.equal(git("app", "status", "--porcelain"), "")
	agent := "etc/supervisor/conf.d/infra-nightwatch-site.conf"
	argv := []string{f.path("bin/php8.4"), app + "/artisan", "nightwatch:agent", "--listen-on=127.0.0.1:2407"}
	f.write(agent, "# Managed by infra-scripts laravel-nightwatch: site\ndirectory="+app+"\ncommand="+strings.Join(argv, " ")+"\n")
	f.write("proc/123/cmdline", strings.Join(argv, "\x00")+"\x00")
	f.write("proc/123/environ", "SUPERVISOR_PROCESS_NAME=other\x00")
	run(0)
	f.absent("signalled")
	f.write("proc/123/environ", "SUPERVISOR_PROCESS_NAME=infra-nightwatch-site\x00")
	f.contains(run(0), "Requested Nightwatch agent restart")
	f.equal(f.read("signalled"), "123\n")
	f.remove(agent)

	publish("queued.txt", "follow-up")
	t.Setenv("DEPLOY_COMMIT_SHA", deployed)
	run(0)
	f.equal(git("app", "rev-parse", "HEAD"), deployed)
	t.Setenv("DEPLOY_COMMIT_SHA", "")
	stages := []string{"composer", "npm ci --include=dev", "npm run build", "migrate", "optimize", "queue:restart"}
	full := []string{app, "main", "8.5", "--migrate", "--queue-restart"}
	run(0, full...)
	f.equal(f.read("events"), strings.Join(stages, "\n")+"\n")
	f.equal(f.read("targets"), strings.Repeat(f.path("bin/php8.5")+"\n", 6))
	f.contains(f.read("args"), "artisan migrate --force --no-interaction")
	run(1, app, "main", "auto")
	f.write("etc/php/8.5/fpm/pool.d/infra-site.conf", "php_admin_value[open_basedir] = "+app+"/\n")
	run(0, app, "main", "auto")
	f.equal(f.read("targets"), strings.Repeat(f.path("bin/php8.5")+"\n", 4))
	run(0, app, "main", "8.4", "--horizon-terminate")
	f.equal(f.read("events"), defaultStages+"horizon:terminate\n")
	for i, stage := range stages {
		t.Setenv("FAIL_STAGE", stage)
		run(23, full...)
		f.equal(f.read("events"), strings.Join(stages[:i+1], "\n")+"\n")
	}
	t.Setenv("FAIL_STAGE", "")
	lock, err := os.Open(f.path("app/.git/infra-deploy.lock"))
	f.must(err)
	f.must(syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB))
	f.contains(run(1), "Another deployment")
	f.must(lock.Close())
	f.write("app/extra", "local")
	f.contains(run(1), "local changes")
	f.remove("app/extra")
	f.write("app/version.txt", "dirty")
	f.contains(run(1), "local changes")
	git("app", "restore", "version.txt")
	git("app", "checkout", "--detach", "-q")
	f.contains(run(1), "Detached HEAD")
	git("app", "checkout", "-q", "main")
	git("app", "commit", "--allow-empty", "-qm", "local")
	f.contains(run(1), "ahead of or diverged")
	publish("version.txt", "third")
	f.contains(run(1), "ahead of or diverged")
	git("app", "reset", "--hard", "HEAD~1")
	before := git("app", "rev-parse", "HEAD")
	publish(".env", "tracked")
	f.contains(run(1), "incoming commit tracks .env")
	f.equal(git("app", "rev-parse", "HEAD"), before)
	git("writer", "rm", ".env")
	publish("package.json", `{"packageManager":"yarn@1"}`)
	f.contains(run(1), "another manager")
	publish("package.json", "{}")
	f.contains(run(1), "define a build script")
	publish("package.json", pkg)
	run(0)
	f.command(1, "git", "-C", "app", "config", "--get", "core.sshCommand")

	receiver := newReceiver(f)
	previous := git("app", "rev-parse", "HEAD")
	target := publish("version.txt", "report")
	run(0)
	start, end := receiver.next("deployment.started"), receiver.next("deployment.succeeded")
	if start["id"] == end["id"] || start["correlation_id"] != end["correlation_id"] {
		t.Fatal(end)
	}
	data := end["data"].(map[string]any)
	context := end["context"].(map[string]any)
	state := data["git"].(map[string]any)
	if context["team"] != "web" ||
		context["ticket"] != float64(42) ||
		data["github"].(map[string]any)["sha"] != "trigger-revision" {
		t.Fatal(end)
	}
	if state["before_sha"] != previous ||
		state["target_sha"] != target ||
		state["checkout_sha"] != target ||
		state["incoming_commits"] != float64(1) ||
		state["commit"].(map[string]any)["subject"] != "Update version.txt" {
		t.Fatal(state)
	}
	if data["stage"] != "optimize" || data["exit_code"] != float64(0) || data["duration_seconds"].(float64) < 0 {
		t.Fatal(data)
	}
	t.Setenv("FAIL_STAGE", "npm run build")
	run(23)
	receiver.next("deployment.started")
	failed := receiver.next("deployment.failed")
	data = failed["data"].(map[string]any)
	if failed["correlation_id"] == end["correlation_id"] || data["stage"] != "asset_build" || data["exit_code"] != float64(23) {
		t.Fatal(failed)
	}
	receiver.unavailable.Store(true)
	f.contains(run(23), "HTTP 503")
	t.Setenv("FAIL_STAGE", "")
	f.contains(run(0), "HTTP 503")
}

type receiver struct {
	f           *fixture
	events      chan map[string]any
	unavailable atomic.Bool
}

func newReceiver(f *fixture) *receiver {
	r := &receiver{f: f, events: make(chan map[string]any, 16)}
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		body, err := io.ReadAll(req.Body)
		mac := hmac.New(sha256.New, []byte("fixture-secret"))
		mac.Write(body)
		if err != nil ||
			req.Method != "POST" ||
			req.Header.Get("X-Hub-Signature-256") != "sha256="+hex.EncodeToString(mac.Sum(nil)) ||
			req.UserAgent() != "infra-scripts-deploy-reporter/1.0" {
			f.Error("invalid signed request")
		}
		if strings.Contains(string(body), "fixture-secret") || strings.Contains(string(body), "preserve-this-key") {
			f.Error("leaked secret")
		}
		var event map[string]any
		if err := json.Unmarshal(body, &event); err != nil {
			f.Error(err)
		}
		r.events <- event
		if r.unavailable.Load() {
			w.WriteHeader(503)
		}
	}))
	f.Cleanup(server.Close)
	f.write("certificate.pem", string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})))
	f.write("report.json", `{"url":"`+server.URL+`/messages","secret":"fixture-secret","app":"demo","environment":"staging","context":{"team":"web"}}`)
	f.Setenv("SSL_CERT_FILE", f.path("certificate.pem"))
	f.Setenv("DEPLOY_REPORT_CONFIG", f.path("report.json"))
	f.Setenv("GITHUB_SHA", "trigger-revision")
	f.Setenv("DEPLOY_REPORT_CONTEXT_JSON", `{"ticket":42}`)
	return r
}

func (r *receiver) next(kind string) map[string]any {
	select {
	case event := <-r.events:
		if event["type"] != kind {
			r.f.Fatal(event)
		}
		return event
	default:
		r.f.Fatalf("missing %s webhook", kind)
		return nil
	}
}

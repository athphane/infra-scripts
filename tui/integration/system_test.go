package integration

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/google/shlex"
)

func TestRuns(t *testing.T) {
	f := setup(t)
	run := func(code int, body string) string {
		return f.command(code, "bash", "-c", "source scripts/common.sh\n"+body)
	}
	record := func(name string) map[string]any {
		var data map[string]any
		f.must(json.Unmarshal([]byte(f.read("state/runs/"+name+".json")), &data))
		return data
	}
	f.contains(f.run(0, "status"), "No run history")
	f.equal(strings.Join(strings.Fields(f.run(0, "status", "--json")), ""), "[]")
	f.absent("state/runs")
	const start = "run_start install-nginx server"
	meta := "quote\" slash\\ tab\t newline\n control\x01"
	t.Setenv("TEST_METADATA", meta)
	run(0, start+` "$TEST_METADATA"`)
	first := record("install-nginx")
	if first["result"] != "succeeded" ||
		first["last_success_at"] != first["finished_at"] ||
		first["options"].([]any)[0] != meta ||
		len(first["code_sha256"].(string)) != 64 {
		t.Fatal(first)
	}
	f.contains(run(1, start+"\nfalse"), "Previous run: succeeded")
	failed := record("install-nginx")
	if failed["result"] != "failed" || failed["last_success_at"] != first["last_success_at"] {
		t.Fatal(failed)
	}
	for _, args := range []string{
		"install-php 8.4 require_all=true",
		"install-php 8.5",
		"setup mysql",
		"setup docker",
		"install-docker admin",
		"site app.example.com",
		"site other.example.com",
	} {
		run(0, "run_start "+args)
		fields := strings.Fields(args)
		f.equal(record(fields[0] + "-" + fields[1])["target"].(string), fields[1])
	}
	run(0, "run_start doctor server")
	success := record("doctor")["last_success_at"]
	run(2, "run_start doctor server\nexit 2")
	if data := record("doctor"); data["result"] != "warnings" || data["last_success_at"] != success {
		t.Fatal(data)
	}

	run(7, start+"\nrun_cleanup() { touch cleaned; }\nexit 7")
	f.read("cleaned")
	run(1, start+"\nrun_cleanup() { false; touch unreachable; }")
	f.absent("unreachable")
	for signal, code := range map[string]int{"TERM": 143, "INT": 130} {
		run(code, start+"\nkill -"+signal+" $$")
		if data := record("install-nginx"); data["exit_code"] != float64(code) {
			t.Fatal(data)
		}
	}
	run(-1, start+"\nkill -KILL $$")
	if data := record("install-nginx"); data["result"] != "running" || data["exit_code"] != nil || data["finished_at"] != "" {
		t.Fatal(data)
	}
	path := "state/runs/install-nginx"
	saved := f.read(path + ".json")
	f.contains(f.command(1, "flock", path+".lock", "bash", "-c", "source scripts/common.sh\n"+start), "Another run is active")
	f.equal(f.read(path+".json"), saved)
	broken := start + "\nrun_write_record() { return 1; }"
	f.contains(run(1, broken), "unable to finalize run history")
	run(7, broken+"\nexit 7")
	run(0, start)
	for _, file := range []string{"scripts/lib/packages.sh", "scripts/lib/laravel-worker-preflight.php"} {
		previous := record("install-nginx")["code_sha256"]
		f.write(file, f.read(file)+"\n")
		run(0, start)
		if record("install-nginx")["code_sha256"] == previous {
			t.Fatal(file)
		}
	}
	f.contains(f.run(0, "status"), "install-php-8.4", "History only")
	var records []any
	f.must(json.Unmarshal([]byte(f.run(0, "status", "--json")), &records))
	if len(records) != 9 {
		t.Fatal(len(records))
	}
	f.mode("state", 0700)
	f.mode("state/runs", 0700)
	entries, err := os.ReadDir(f.path("state/runs"))
	f.must(err)
	for _, entry := range entries {
		f.mode("state/runs/"+entry.Name(), 0600)
	}
	f.write("scripts/lib/packages.sh", f.read("scripts/lib/packages.sh")+`
require_ubuntu() { :; }
dpkg() { echo amd64; }
refresh_packages() { return 19; }
`)
	f.run(19, "install-nodejs")
	if data := record("install-nodejs"); data["exit_code"] != float64(19) {
		t.Fatal(data)
	}
	files, err := filepath.Glob(f.path("scripts/*.sh"))
	f.must(err)
	for _, file := range files {
		name := strings.TrimSuffix(filepath.Base(file), ".sh")
		if strings.HasPrefix(name, "install-") {
			f.contains(f.run(-1, name, "unexpected", "--invalid"), "Usage:")
		}
		if name != "infra" && name != "common" && name != "status" && name != "deploy-laravel" {
			f.contains(f.read("scripts/"+name+".sh"), "run_start "+name+" ")
		}
	}
	f.link(f.path("victim"), "state/runs/https-bad.example.com.json")
	run(1, "run_start https bad.example.com")
	f.absent("victim")
	f.link(f.path("state"), "linked")
	t.Setenv("INFRA_STATE_DIR", f.path("linked"))
	run(1, start)
	f.write("blocked", "")
	t.Setenv("INFRA_STATE_DIR", f.path("blocked"))
	run(1, start+"\ntouch unreachable")
	f.absent("unreachable")
}

func TestDockerAccess(t *testing.T) {
	f := setup(t)
	uid := strconv.Itoa(os.Getuid())
	if os.Getuid() < 1000 || os.Getuid() == 1001 {
		uid = "1002"
	}
	t.Setenv("ADMIN_ID", uid)
	runtime := "run/user/1001"
	socket := runtime + "/docker.sock"
	dir := "owner/.config/systemd/user/docker.service.d/"
	dropin := dir + "90-infra-admin-admin.conf"
	f.dirs("admin " + runtime)
	f.write(dir+"other.conf", "[Service]\nEnvironment=EXISTING=yes\n")
	f.edit("docker-access", "/run/user/", f.path("run/user")+"/", "PATH=/usr/local/bin:/usr/bin:/bin", "PATH="+os.Getenv("PATH"))
	f.write("scripts/common.sh", f.read("scripts/common.sh")+"\nrun_start() { :; }\n")
	f.mock("getent", `name=${@: -1}
case $name in
 owner) uid=1001 ;;
 admin) uid=$ADMIN_ID ;;
 *) exit 2 ;;
esac
echo "$name:x:$uid:$uid::$TEST_ROOT/$name:/bin/bash"`)
	for _, name := range []string{"id", "stat"} {
		f.mock(name, `[[ ${@: -1} == *owner ]] && echo 1001 || echo "$ADMIN_ID"`)
	}
	f.mock("runuser", `shift 3
exec "$@"`)
	f.mock("systemctl", `echo "systemctl $*" >> "$HOME/../calls"
if [[ $* == *show* ]]; then echo notify; fi`)
	f.mock("docker", `echo "$USER docker $*" >> "$HOME/../calls"
case "$1 $2" in
 --host*) if [[ -f $HOME/../wrong ]]; then echo '["name=seccomp"]'; else echo '["name=rootless"]'; fi ;;
 "context inspect") cat "$HOME/$3" ;;
 "context create") [[ $USER == admin ]]; arg=${@: -1}; echo "${arg#host=}" > "$HOME/$3" ;;
 "context use") echo "$3" > "$HOME/current" ;;
 --context*) [[ $USER == admin && $3 == ps && $(cat "$HOME/$2") == unix://*/docker.sock ]] ;;
 *) exit 98 ;;
esac`)
	for _, args := range [][]string{
		{"owner", "admin", "--invalid"},
		{"owner", "owner"},
		{"owner", "root"},
		{"missing", "admin"},
		{"owner", "admin"},
	} {
		f.run(1, "docker-access", args...)
	}
	f.absent(dropin)
	listen := func() *net.UnixListener {
		f.must(os.Chmod(f.path(runtime), 0700))
		l, err := net.ListenUnix("unix", &net.UnixAddr{Name: f.path(socket), Net: "unix"})
		f.must(err)
		f.must(os.Chmod(f.path(socket), 0660))
		return l
	}
	acl := func(path string) string { return f.command(0, "getfacl", "-cpn", path) }
	verify := func() {
		f.contains(acl(runtime), "user:"+uid+":--x", "other::---")
		f.contains(acl(socket), "user:"+uid+":rw-", "other::---")
	}
	l := listen()
	defer l.Close()
	f.write("wrong", "")
	f.run(1, "docker-access", "owner", "admin")
	f.absent(dropin)
	f.reject(acl(runtime), "user:"+uid+":")
	f.remove("wrong")
	f.run(0, "docker-access", "owner", "admin")
	verify()
	saved := f.read(dropin)
	f.absent("admin/current")
	f.equal(f.read("admin/rootless-owner"), "unix://"+f.path(socket)+"\n")
	f.run(0, "docker-access", "owner", "admin", "--use")
	f.equal(f.read("admin/current"), "rootless-owner\n")
	f.equal(f.read(dropin), saved)
	f.write(dropin, "[Service]\n# previous\n")
	f.run(0, "docker-access", "owner", "admin")
	f.equal(f.read(f.one(dir+"*.backup.*")), "[Service]\n# previous\n")
	f.write("admin/rootless-owner", "ssh://another-host")
	before := f.read("calls")
	f.contains(f.run(1, "docker-access", "owner", "admin"), "already points elsewhere")
	f.reject(f.read("calls")[len(before):], "daemon-reload")
	f.equal(f.read(dir+"other.conf"), "[Service]\nEnvironment=EXISTING=yes\n")
	f.must(l.Close())
	f.remove(runtime)
	f.dirs(runtime)
	second := listen()
	defer second.Close()
	for _, line := range strings.Split(saved, "\n") {
		if cmd, ok := strings.CutPrefix(line, "ExecStartPost="); ok {
			args, err := shlex.Split(strings.ReplaceAll(strings.TrimPrefix(cmd, "-"), "%t", f.path(runtime)))
			f.must(err)
			f.command(0, args[0], args[1:]...)
		}
	}
	verify()
	f.reject(f.read("calls"), " restart ", " stop ", " start ")
}

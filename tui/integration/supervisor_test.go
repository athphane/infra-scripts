package integration

import (
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Run only an explicitly selected Supervisor installation. All control commands
// use the private socket and no application code runs in this daemon.
func (f *fixture) supervisorSmoke(bin, generated string) {
	current, err := user.Current()
	f.must(err)
	socket := f.path("smoke.sock")
	config := f.path("smoke.conf")
	control := filepath.Join(bin, "supervisorctl")
	program := strings.Replace(generated, "user=site\n", "user="+current.Username+"\n", 1)
	program = regexp.MustCompile(`(?m)^command=.*$`).ReplaceAllString(program, "command=/bin/sleep 300")
	settings := fmt.Sprintf(`[unix_http_server]
file=%s
[supervisord]
logfile=%s/smoke.log
pidfile=%s/smoke.pid
childlogdir=%s
[rpcinterface:supervisor]
supervisor.rpcinterface_factory=supervisor.rpcinterface:make_main_rpcinterface
[supervisorctl]
serverurl=unix://%s
`, socket, f.root, f.root, f.root, socket) + program
	f.write("smoke.conf", settings)
	daemon := exec.Command(filepath.Join(bin, "supervisord"), "-n", "-c", config)
	daemon.Dir = f.root
	daemon.Stderr = os.Stderr
	f.must(daemon.Start())
	defer func() {
		daemon.Process.Signal(syscall.SIGTERM)
		timer := time.AfterFunc(10*time.Second, func() { daemon.Process.Kill() })
		defer timer.Stop()
		if err := daemon.Wait(); err != nil {
			f.Errorf("Supervisor shutdown: %v", err)
		}
	}()

	pattern := regexp.MustCompile(`RUNNING\s+pid (\d+),`)
	wait := func(count int, old string) string {
		deadline := time.Now().Add(15 * time.Second)
		var status []byte
		for time.Now().Before(deadline) {
			status, err = exec.Command(control, "-c", config, "status").CombinedOutput()
			matches := pattern.FindAllStringSubmatch(string(status), -1)
			if err == nil && len(matches) == count && (old == "" || !strings.Contains(string(status), "pid "+old+",")) {
				return matches[0][1]
			}
			time.Sleep(100 * time.Millisecond)
		}
		f.Fatalf("workers did not reach RUNNING: %s", status)
		return ""
	}
	pid := wait(2, "")
	number, err := strconv.Atoi(pid)
	f.must(err)
	f.must(syscall.Kill(number, syscall.SIGTERM))
	wait(2, pid)

	f.write("smoke.conf", strings.Replace(settings, "numprocs=2", "numprocs=1", 1))
	f.command(0, control, "-c", config, "reread")
	f.command(0, control, "-c", config, "update", "infra-laravel-site-default")
	wait(1, "")
	f.equal(strings.TrimSpace(f.command(0, control, "-c", config, "pid")), strconv.Itoa(daemon.Process.Pid))
}

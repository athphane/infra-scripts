package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"charm.land/huh/v2"
)

var operations = map[string]string{
	"nightwatch-install": "Install Nightwatch",
	"nightwatch-start":   "Start Nightwatch",
	"nightwatch-stop":    "Stop Nightwatch",
	"nightwatch-restart": "Restart Nightwatch",
	"switch-php":         "Switch PHP version",
	"create-site":        "Create site", "create-database": "Create MySQL database", "doctor": "Server diagnostics",
	"deploy": "Deploy Laravel", "https": "Configure HTTPS", "scheduler": "Configure scheduler", "worker-add": "Add worker group",
	"worker-start": "start", "worker-stop": "stop", "worker-restart": "restart",
}

func validateOperation(args []string) error {
	if len(args) == 0 || operations[args[0]] == "" {
		return errors.New("unknown operation")
	}
	switch args[0] {
	case "create-site", "create-database", "doctor":
		if len(args) != 1 {
			return errors.New("server operations take no domain")
		}
		return nil
	case "worker-start", "worker-stop", "worker-restart":
		if len(args) != 3 || !accountPattern.MatchString(args[2]) {
			return errors.New("provide a managed worker group")
		}
	default:
		if len(args) != 2 {
			return errors.New("expected one domain")
		}
	}
	if !validDomain(args[1]) {
		return errors.New("provide a lowercase site domain or alias")
	}
	return nil
}

func manageDirect(args []string) error {
	if os.Geteuid() != 0 || !terminal() {
		return errors.New("management requires sudo and a terminal")
	}
	if err := validateOperation(args); err != nil {
		return err
	}
	var s site
	group := ""
	if len(args) > 1 {
		data, err := localInventory(context.Background())
		if err != nil {
			return err
		}
		sites := filterSites(data.Sites, args[1])
		if len(sites) != 1 {
			return errors.New("expected exactly one enabled site for this domain or alias")
		}
		s = sites[0]
	}
	if len(args) == 3 {
		group = args[2]
	}
	return manage(s, operations[args[0]], group)
}

func siteActions(s site) []string {
	var actions []string
	if s.Exposure == "direct" {
		actions = append(actions, "Configure HTTPS")
	}
	if len(s.Workers) > 0 {
		actions = append(actions, "Control worker group")
	}
	if s.Laravel && versionPattern.MatchString(s.PHP) && accountPattern.MatchString(s.User) && s.User != "root" {
		actions = append(actions, "Add worker group", "Configure scheduler", "Deploy Laravel", "Switch PHP version")
		if s.Nightwatch == nil {
			actions = append(actions, "Install Nightwatch")
		} else if s.Nightwatch.Endpoint != "" {
			actions = append(actions, "Start Nightwatch", "Stop Nightwatch", "Restart Nightwatch")
		}
	}
	return actions
}

type operation struct {
	args    []string
	warning string
	owner   string
}

func input(title string, value *string, optional bool) *huh.Input {
	return huh.NewInput().Title(title).Value(value).Validate(func(text string) error {
		text = strings.TrimSpace(text)
		if (!optional && text == "") || strings.HasPrefix(text, "-") || safe(text) != text {
			return errors.New("use printable values that do not begin with a dash")
		}
		return nil
	})
}

func form(fields ...huh.Field) error {
	if !terminal() {
		return errors.New("interactive action requires a terminal")
	}
	if err := huh.NewForm(huh.NewGroup(fields...)).Run(); err != nil {
		return cancelled
	}
	return nil
}

func createSite() (operation, error) {
	var domain, owner, aliases string
	kind, err := choose("Site type", []string{"php", "static", "proxy"})
	if err != nil {
		return operation{}, err
	}
	exposure, err := choose("Exposure", []string{"direct", "tunnel"})
	if err != nil {
		return operation{}, err
	}
	fields := []huh.Field{input("Primary domain", &domain, false), input("Linux username or proxy label", &owner, false), input("Aliases, comma separated (optional)", &aliases, true)}
	var value string
	if kind == "php" {
		fields = append(fields, input("Installed PHP version", &value, false))
	}
	if kind == "proxy" {
		fields = append(fields, input("Local HTTP upstream port", &value, false))
	}
	if err = form(fields...); err != nil {
		return operation{}, err
	}
	if !validDomain(domain) {
		return operation{}, errors.New("invalid domain")
	}
	args := []string{"site.sh", domain, owner, kind, exposure}
	if kind == "php" {
		if !versionPattern.MatchString(value) {
			return operation{}, errors.New("expected PHP major.minor")
		}
		args = append(args, value)
	}
	if kind == "proxy" {
		port, err := strconv.ParseUint(value, 10, 16)
		if err != nil || port == 0 {
			return operation{}, errors.New("expected a port between 1 and 65535")
		}
		args = append(args, "http://127.0.0.1:"+value)
	}
	if aliases != "" {
		for _, alias := range strings.Split(aliases, ",") {
			alias = strings.TrimSpace(alias)
			if !validDomain(alias) {
				return operation{}, errors.New("invalid alias")
			}
			args = append(args, "--alias", alias)
		}
	}
	warning := "Enable the site and reload nginx."
	if kind != "proxy" {
		warning += " Create a user and empty site directory."
	}
	return operation{args: args, warning: warning}, nil
}

func addWorker(s site) (operation, error) {
	name, count := "default", "1"
	var connection, queues, visibility string
	err := form(input("New group", &name, false), input("Queue connection", &connection, false),
		input("Queues in priority order (optional)", &queues, true), input("Processes", &count, false),
		input("SQS visibility timeout in seconds (optional)", &visibility, true))
	if err != nil {
		return operation{}, err
	}
	if !accountPattern.MatchString(name) {
		return operation{}, errors.New("invalid group name")
	}
	path := "/etc/supervisor/conf.d/infra-laravel-" + s.User + "-" + name + ".conf"
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		return operation{}, errors.New("group already exists or cannot be inspected")
	}
	args := []string{"laravel-worker.sh", s.User, s.Path, s.PHP, connection, "--name", name, "--processes", count}
	if queues != "" {
		args = append(args, "--queue", queues)
	}
	if visibility != "" {
		args = append(args, "--visibility-timeout", visibility)
	}
	return operation{args: args, warning: "Start processing real jobs with default tuning."}, nil
}

func phpAlternatives(root, current string) []string {
	var versions []string
	for _, dir := range files(filepath.Join(root, "etc/php/*")) {
		version := filepath.Base(dir)
		if version == current || !versionPattern.MatchString(version) {
			continue
		}
		cli, err := os.Stat(filepath.Join(root, "usr/bin/php"+version))
		if err != nil || !cli.Mode().IsRegular() || cli.Mode().Perm()&0111 == 0 {
			continue
		}
		if regular(dir+"/fpm/php.ini") && regular(filepath.Join(root, "usr/sbin/php-fpm"+version)) {
			versions = append(versions, version)
		}
	}
	return versions
}

func switchPHP(s site) (operation, error) {
	versions := phpAlternatives("/", s.PHP)
	if len(versions) == 0 {
		return operation{}, errors.New("install another PHP CLI and FPM version with install-php.sh first")
	}
	target, err := choose("Switch from PHP "+s.PHP+" to", versions)
	if err != nil {
		return operation{}, err
	}
	health := "/"
	if err := form(input("Local health check path (HTTP 2xx or 3xx)", &health, false)); err != nil {
		return operation{}, err
	}
	if !regexp.MustCompile(`^/[a-zA-Z0-9_./-]*$`).MatchString(health) {
		return operation{}, errors.New("expected a local path such as /up")
	}
	return operation{
		args:    []string{"switch-php.sh", s.Domain, target, health},
		warning: fmt.Sprintf("PHP %s → %s. Reload both FPM services, restart managed workers and update managed cron. Brief interruption possible. Check external deployment pins.", s.PHP, target),
	}, nil
}

func prepare(s site, action, group string) (operation, error) {
	var op operation
	if s.Domain != "" && group == "" && !slices.Contains(siteActions(s), action) {
		return op, errors.New("action unavailable for this site")
	}
	switch action {
	case "Create site":
		return createSite()
	case "Create MySQL database":
		var name string
		if err := form(input("New MySQL database name", &name, false)); err != nil {
			return op, err
		}
		if len(name) > 27 || !accountPattern.MatchString(name) {
			return op, errors.New("invalid database name")
		}
		op.args = []string{"database.sh", name}
		op.warning = "Create database and local accounts. Credentials saved in /root/database-" + name + ".txt. No automatic rollback."
	case "Server diagnostics":
		op.args = []string{"doctor.sh"}
		op.warning = "Check server health and record the diagnostic run."
	case "Configure HTTPS":
		var email string
		if err := form(input("Certificate contact email", &email, false)); err != nil {
			return op, err
		}
		if !regexp.MustCompile(`^[^@\s]+@[^@\s]+$`).MatchString(email) {
			return op, errors.New("invalid contact email")
		}
		op.args = append([]string{"https.sh", s.Domain, email}, s.Aliases...)
		op.warning = "Accept CA terms, request certificates for all names, enable redirects and renewal."
	case "Switch PHP version":
		return switchPHP(s)
	case "Install Nightwatch":
		op.args = []string{"laravel-nightwatch.sh", s.User, s.Domain, s.PHP}
		op.warning = "Start a supervised agent. If the default port is busy, append a free local endpoint to .env. Refresh cached configuration."
	case "Start Nightwatch", "Stop Nightwatch", "Restart Nightwatch":
		verb := strings.ToLower(strings.TrimSuffix(action, " Nightwatch"))
		op.args = []string{"supervisorctl", "-c", "/etc/supervisor/supervisord.conf", verb, s.agentProgram()}
		op.warning = "Change the Nightwatch agent for this site. Events cannot be delivered while stopped."
	case "Configure scheduler":
		op.args = []string{"laravel-scheduler.sh", s.User, s.Path, s.PHP}
		op.warning = "Update the managed cron entry. Run every minute and journal exit codes."
	case "Add worker group":
		return addWorker(s)
	case "Deploy Laravel":
		var branch, restart string
		var migrate bool
		err := form(input("Existing deployment branch", &branch, false),
			huh.NewConfirm().Title("Run database migrations?").Value(&migrate),
			huh.NewSelect[string]().Title("After deployment").Options(
				huh.NewOption("No restart", ""),
				huh.NewOption("Restart queues", "--queue-restart"),
				huh.NewOption("Terminate Horizon", "--horizon-terminate"),
			).Value(&restart),
		)
		if err != nil {
			return op, err
		}
		op.args = []string{"deploy-laravel.sh", s.Path, branch, s.PHP}
		if migrate {
			op.args = append(op.args, "--migrate")
		}
		if restart != "" {
			op.args = append(op.args, restart)
		}
		op.owner = s.User
		op.warning = "Update the live checkout, install dependencies and build assets. No automatic rollback. Configured webhooks will run."
	case "Control worker group", "start", "restart", "stop":
		if group == "" {
			var names []string
			for _, g := range s.Workers {
				names = append(names, g.Name)
			}
			var err error
			group, err = choose("Managed group", names)
			if err != nil {
				return op, err
			}
			action, err = choose("Supervisor action", []string{"start", "stop", "restart"})
			if err != nil {
				return op, err
			}
		}
		for _, g := range s.Workers {
			if g.Name == group {
				op.args = []string{"supervisorctl", "-c", "/etc/supervisor/supervisord.conf", action, g.Program + ":*"}
				op.warning = "Change all processes in this group. Supervisor may wait for active jobs."
				return op, nil
			}
		}
		return op, errors.New("unknown managed worker group for this site")
	default:
		return op, errors.New("unknown action")
	}
	return op, nil
}

func runFromMenu(s site, action, group string) error {
	err := manage(s, action, group)
	if errors.Is(err, cancelled) {
		return err
	}
	status := action + " completed"
	if err != nil {
		status = action + " · " + err.Error() + ". Review output for partial changes."
	}
	var exit *exec.ExitError
	if action == "Server diagnostics" && errors.As(err, &exit) {
		switch exit.ExitCode() {
		case 1:
			status = "Diagnostics reported failures. Review the output above."
		case 2:
			status = "Diagnostics completed with warnings."
		}
	}
	_, _ = choose(status, []string{"Return to dashboard"})
	return err
}

func manage(s site, action, group string) error {
	op, err := prepare(s, action, group)
	if err != nil {
		return err
	}
	hostname, _ := os.Hostname()
	owner := op.owner
	if owner == "" {
		owner = "root"
	}
	target := s.Domain
	if target == "" {
		target = "Server"
	}
	preview := fmt.Sprintf("%s · %s · %s · as %s\n%s\n%s",
		hostname, target, action, owner, op.warning, shellArgs(op.args...))
	if err = confirm(preview); err != nil {
		return err
	}
	fmt.Println(cleanText(preview))
	return execute(op)
}

func execute(op operation) error {
	path := filepath.Join(scriptsDir(), op.args[0])
	if op.args[0] == "supervisorctl" {
		path = "/usr/bin/supervisorctl"
	}
	cmd := exec.Command(path, op.args[1:]...)
	if op.owner != "" {
		// Only expose the deployment script and reporter to the site account.
		dir, err := os.MkdirTemp("/run", "infra-deploy-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(dir)
		script, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err = os.WriteFile(dir+"/deploy-laravel.sh", script, 0644); err != nil {
			return err
		}
		binary, err := os.ReadFile("/proc/self/exe")
		if err != nil {
			return err
		}
		if err = os.WriteFile(dir+"/infra", binary, 0755); err != nil {
			return err
		}
		if err = os.Chmod(dir, 0755); err != nil {
			return err
		}
		cmd = exec.Command("/bin/bash", append([]string{dir + "/deploy-laravel.sh"}, op.args[1:]...)...)
		if err = asOwner(cmd, op.owner); err != nil {
			return err
		}
	}
	cmd.Dir = "/"
	pipe, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	cmd.Stderr = cmd.Stdout
	if err = cmd.Start(); err != nil {
		return err
	}
	reader := bufio.NewReader(pipe)
	for {
		line, err := reader.ReadString('\n')
		fmt.Print(cleanText(line))
		if err != nil {
			break
		}
	}
	return cmd.Wait()
}

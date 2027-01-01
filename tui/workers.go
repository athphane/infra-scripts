package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

var (
	groupPattern      = regexp.MustCompile(`^infra-laravel-([a-z][a-z0-9_]{0,30})-([a-z][a-z0-9_]{0,30})\.conf$`)
	connectionPattern = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_-]*$`)
	queuePattern      = regexp.MustCompile(`^[A-Za-z0-9_.,{}:-]+$`)
	processPattern    = regexp.MustCompile(`^([a-z0-9_-]+):([a-z0-9_-]+)_([0-9]+)\s+(RUNNING|STARTING|STOPPING|STOPPED|EXITED|BACKOFF|FATAL|UNKNOWN)\b(?:\s+(pid \d+, uptime (?:\d+ days?, )?\d+:\d+:\d+))?`)
)

func readGroup(path string, s site, name string) (*worker, error) {
	invalid := errors.New("invalid worker configuration")
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return nil, invalid
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	lines := strings.Split(string(raw), "\n")
	if strings.TrimSpace(lines[0]) != "# Managed by infra-scripts laravel-worker: "+s.User+"/"+name {
		return nil, nil
	}
	program := strings.TrimSuffix(filepath.Base(path), ".conf")
	settings := map[string]string{}
	active := false
	for _, line := range lines[1:] {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "[") {
			active = line == "[program:"+program+"]"
			continue
		}
		if !active || line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		key = strings.TrimSpace(key)
		if _, duplicate := settings[key]; !ok || duplicate {
			return nil, invalid
		}
		settings[key] = strings.TrimSpace(value)
	}
	if settings["user"] == "" || settings["directory"] == "" {
		return nil, invalid
	}
	if settings["user"] != s.User || filepath.Clean(settings["directory"]) != s.Path {
		return nil, nil
	}
	args := strings.Fields(settings["command"])
	expected, err := strconv.Atoi(settings["numprocs"])
	if err != nil || expected < 1 || len(args) < 4 || args[1] != s.Path+"/artisan" || args[2] != "queue:work" || !connectionPattern.MatchString(args[3]) {
		return nil, invalid
	}
	group := &worker{Name: name, Program: program, Connection: args[3], Queue: "connection default", Expected: expected, Processes: []string{}}
	for _, arg := range args[4:] {
		if value, ok := strings.CutPrefix(arg, "--queue="); ok {
			if !queuePattern.MatchString(value) {
				return nil, invalid
			}
			group.Queue = value
		}
	}
	return group, nil
}

func attachWorkers(ctx context.Context, root string, sites []site) {
	dir := filepath.Join(root, "etc/supervisor/conf.d")
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	groups := map[string]*worker{}
	agents := map[string]*nightwatchAgent{}
	for i := range sites {
		s := &sites[i]
		if s.Type != "php" {
			continue
		}
		if err != nil {
			s.WorkersError = "Cannot read Supervisor configuration directory"
			continue
		}
		if s.Laravel && accountPattern.MatchString(s.User) {
			s.Nightwatch = detectAgent(dir, *s)
			if s.Nightwatch != nil && s.Nightwatch.Endpoint != "" {
				agents[s.agentProgram()] = s.Nightwatch
			}
		}
		for _, entry := range entries {
			match := groupPattern.FindStringSubmatch(entry.Name())
			if match == nil || match[1] != s.User {
				continue
			}
			group, err := readGroup(filepath.Join(dir, entry.Name()), *s, match[2])
			if err != nil {
				s.WorkersError = "Cannot read one or more managed worker configurations"
				continue
			}
			if group != nil {
				s.Workers = append(s.Workers, *group)
			}
		}
		for j := range s.Workers {
			groups[s.Workers[j].Program] = &s.Workers[j]
		}
	}
	if len(groups) == 0 && len(agents) == 0 {
		return
	}
	raw, err := output(ctx, "supervisorctl", "-c", filepath.Join(root, "etc/supervisor/supervisord.conf"), "status")
	// Supervisor also returns 3 for an unrelated stopped process.
	var exit *exec.ExitError
	if err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 3) {
		for i := range sites {
			if len(sites[i].Workers) > 0 {
				sites[i].WorkersError = "Supervisor status unavailable"
			}
		}
		return
	}
	for _, group := range groups {
		group.Running = new(int)
	}
	for _, line := range strings.Split(raw, "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 2 && agents[fields[0]] != nil {
			agents[fields[0]].State = safe(fields[1])
			continue
		}
		m := processPattern.FindStringSubmatch(line)
		if m == nil || m[1] != m[2] {
			continue
		}
		group := groups[m[1]]
		if group == nil {
			continue
		}
		if m[4] == "RUNNING" {
			(*group.Running)++
		}
		description := m[2] + "_" + m[3] + "  " + m[4]
		if m[5] != "" {
			description += "  " + m[5]
		}
		group.Processes = append(group.Processes, description)
	}
}

const beginCron = "# BEGIN infra-scripts laravel-scheduler"
const endCron = "# END infra-scripts laravel-scheduler"

var schedulePattern = regexp.MustCompile(`schedule:(run|work)\b`)

func scheduler(s *site, table, daemon string) string {
	lines := strings.Split(table, "\n")
	var entries []string
	markers := 0
	for _, line := range lines {
		if line == beginCron || line == endCron {
			markers++
		}
		if !strings.HasPrefix(strings.TrimSpace(line), "#") && schedulePattern.MatchString(line) {
			entries = append(entries, line)
		}
	}
	if markers == 0 {
		if len(entries) > 0 {
			return "Unmanaged"
		}
		return "No user entry"
	}
	expected := fmt.Sprintf("* * * * * cd '%s' && /usr/bin/php%s artisan schedule:run >> /dev/null 2>&1", s.Path, s.PHP)
	tracked := expected + `; result=$?; /usr/bin/logger -t infra-scheduler -- "` + s.Path + ` exit=$result"; exit "$result"`
	i := slices.Index(lines, beginCron)
	if markers != 2 || i < 0 || i+2 >= len(lines) || lines[i+2] != endCron || len(entries) != 1 || lines[i+1] != entries[0] || (entries[0] != expected && entries[0] != tracked) {
		return "Check crontab"
	}
	s.History = entries[0] == tracked
	return "Configured · cron " + daemon
}

func attachSchedules(ctx context.Context, sites []site) {
	daemon := ""
	for i := range sites {
		s := &sites[i]
		if !s.Laravel {
			continue
		}
		s.History = false
		s.Scheduler = "Unknown"
		if !accountPattern.MatchString(s.User) || s.User == "root" {
			continue
		}
		if daemon == "" {
			daemon, _ = output(ctx, "systemctl", "is-active", "cron")
			if daemon != "active" && daemon != "failed" && daemon != "inactive" {
				daemon = "unknown"
			}
		}
		table, err := output(ctx, "crontab", "-u", s.User, "-l")
		var exit *exec.ExitError
		if err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1 || strings.TrimSpace(string(exit.Stderr)) != "no crontab for "+s.User) {
			continue
		}
		s.Scheduler = scheduler(s, table, daemon)
	}
}

func history(s site) string {
	if !s.History {
		return "Tracking off. Configure the managed scheduler to record future runs."
	}
	account, err := user.Lookup(s.User)
	if err != nil {
		return "Scheduler journal unavailable."
	}
	raw, err := output(context.Background(), "journalctl", "--no-pager", "--quiet", "--reverse", "--output=json", "--lines=30", "--identifier=infra-scheduler", "_UID="+account.Uid)
	if err != nil {
		return "Scheduler journal unavailable."
	}
	var rows []string
	for _, line := range strings.Split(raw, "\n") {
		var event map[string]any
		if json.Unmarshal([]byte(line), &event) != nil {
			continue
		}
		message, _ := event["MESSAGE"].(string)
		value, ok := strings.CutPrefix(message, s.Path+" exit=")
		code, err := strconv.ParseUint(value, 10, 16)
		if !ok || err != nil || len(value) > 3 {
			continue
		}
		stamp, err := strconv.ParseInt(fmt.Sprint(event["__REALTIME_TIMESTAMP"]), 10, 64)
		if err != nil {
			continue
		}
		status := "completed"
		if code != 0 {
			status = fmt.Sprintf("failed (exit %d)", code)
		}
		rows = append(rows, time.UnixMicro(stamp).UTC().Format("2006-01-02 15:04:05 UTC")+"   "+status)
	}
	if len(rows) == 0 {
		return "No recorded scheduler exits in the journal."
	}
	return strings.Join(rows, "\n")
}

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type nightwatchAgent struct {
	Endpoint string `json:"endpoint"`
	State    string `json:"state"`
}

func (s site) agentProgram() string {
	return "infra-nightwatch-" + s.User
}

func detectAgent(dir string, s site) *nightwatchAgent {
	path := filepath.Join(dir, s.agentProgram()+".conf")
	info, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return nil
	}
	invalid := &nightwatchAgent{State: "Check configuration"}
	if err != nil || !info.Mode().IsRegular() {
		return invalid
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return invalid
	}
	lines := strings.Split(string(data), "\n")
	expected := []string{
		"# Managed by infra-scripts laravel-nightwatch: " + s.User,
		"[program:" + s.agentProgram() + "]",
		"directory=" + s.Path,
		"user=" + s.User,
	}
	for i, line := range expected {
		if len(lines) <= i || lines[i] != line {
			return invalid
		}
	}
	prefix := fmt.Sprintf("command=/usr/bin/php%s %s/artisan nightwatch:agent --listen-on=127.0.0.1:", s.PHP, s.Path)
	if len(lines) < 5 || !strings.HasPrefix(lines[4], prefix) {
		return invalid
	}
	port, err := strconv.ParseUint(strings.TrimPrefix(lines[4], prefix), 10, 16)
	if err != nil || port < 1024 {
		return invalid
	}
	return &nightwatchAgent{Endpoint: fmt.Sprintf("127.0.0.1:%d", port), State: "Unknown"}
}

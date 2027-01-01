package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

type server struct {
	Name  string `json:"-"`
	SSH   string `json:"ssh"`
	Group string `json:"group"`
}

type resources struct {
	CPU         float64    `json:"cpu_percent"`
	Memory      float64    `json:"memory_used"`
	MemoryTotal float64    `json:"memory_total"`
	Disk        float64    `json:"disk_used"`
	DiskTotal   float64    `json:"disk_total"`
	Uptime      int        `json:"uptime_seconds"`
	Load        [3]float64 `json:"load"`
}

type worker struct {
	Name       string   `json:"name"`
	Program    string   `json:"program"`
	Connection string   `json:"connection"`
	Queue      string   `json:"queue"`
	Processes  []string `json:"processes"`
	Running    *int     `json:"running"`
	Expected   int      `json:"expected"`
}

type site struct {
	Domain       string           `json:"domain"`
	Type         string           `json:"type"`
	PHP          string           `json:"php"`
	Backend      string           `json:"backend"`
	Nightwatch   *nightwatchAgent `json:"nightwatch,omitempty"`
	Scheduler    string           `json:"scheduler"`
	Certificate  string           `json:"certificate"`
	User         string           `json:"user"`
	Path         string           `json:"path"`
	Upstream     string           `json:"upstream"`
	Exposure     string           `json:"exposure"`
	Laravel      bool             `json:"laravel"`
	History      bool             `json:"history_enabled"`
	Aliases      []string         `json:"aliases"`
	Workers      []worker         `json:"workers"`
	WorkersError string           `json:"workers_error"`
}

type inventory struct {
	Resources resources         `json:"resources"`
	Services  map[string]string `json:"services"`
	Sites     []site            `json:"sites"`
}

type result struct {
	id      int
	servers []server
	data    *inventory
	err     error
}

var (
	labelPattern   = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}$`)
	hostPattern    = regexp.MustCompile(`^([a-zA-Z0-9_][\w.-]*@)?[a-zA-Z0-9_][\w.-]*$`)
	accountPattern = regexp.MustCompile(`^[a-z][a-z0-9_]{0,30}$`)
	versionPattern = regexp.MustCompile(`^\d+\.\d+$`)
	domainPattern  = regexp.MustCompile(`^[a-z0-9][a-z0-9.-]*[a-z0-9]$`)
)

func validDomain(value string) bool {
	return len(value) <= 253 && strings.Contains(value, ".") && !strings.Contains(value, "..") && domainPattern.MatchString(value)
}

func (s server) validate() error {
	if !labelPattern.MatchString(s.Name) || !labelPattern.MatchString(s.Group) || !hostPattern.MatchString(s.SSH) {
		return errors.New("invalid server name, group or SSH destination")
	}
	return nil
}

type registry map[string]server

func registryPath() (string, error) {
	dir, err := os.UserConfigDir()
	return filepath.Join(dir, "infra", "servers.json"), err
}

func loadRegistry() (registry, error) {
	path, err := registryPath()
	if err != nil {
		return nil, err
	}
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return registry{}, nil
	}
	if err != nil {
		return nil, err
	}
	entries := registry{}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()
	if !json.Valid(raw) || decoder.Decode(&entries) != nil || entries == nil {
		return nil, errors.New("invalid server registry")
	}
	for name, s := range entries {
		s.Name = name
		if err := s.validate(); err != nil {
			return nil, err
		}
		entries[name] = s
	}
	return entries, nil
}

func writeJSON(path string, value any) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".infra-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	enc := json.NewEncoder(f)
	enc.SetIndent("", "  ")
	err = enc.Encode(value)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func editServer(s server, remove bool) error {
	entries, err := loadRegistry()
	if err != nil {
		return err
	}
	_, exists := entries[s.Name]
	if remove {
		if !exists {
			return errors.New("unknown server")
		}
		delete(entries, s.Name)
	} else {
		if err = s.validate(); err != nil {
			return err
		}
		if exists {
			return errors.New("server already registered")
		}
		entries[s.Name] = s
	}
	path, err := registryPath()
	if err != nil {
		return err
	}
	return writeJSON(path, entries)
}

func (entries registry) list(name, group string) []server {
	var list []server
	for _, s := range entries {
		if (group == "" || group == s.Group) && (name == "" || s.Name == name) {
			list = append(list, s)
		}
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Name < list[j].Name })
	return list
}

func ssh(ctx context.Context, host, command string, timeout time.Duration) (string, error) {
	if !hostPattern.MatchString(host) {
		return "", errors.New("invalid SSH destination")
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "ssh", "-nT", "-oBatchMode=yes", "-oConnectTimeout=5", "-oStrictHostKeyChecking=yes", "--", host, command)
	output, err := cmd.Output()
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		return "", fmt.Errorf("SSH %s: %w · %s", host, err, safe(strings.TrimSpace(string(exit.Stderr))))
	}
	return strings.TrimSpace(string(output)), err
}

func fetch(ctx context.Context, name string) (*inventory, error) {
	if name == "" {
		return localInventory(ctx)
	}
	entries, err := loadRegistry()
	if err != nil {
		return nil, err
	}
	s, ok := entries[name]
	if !ok {
		return nil, errors.New("unknown server")
	}
	return remoteInventory(ctx, s)
}

func remoteInventory(ctx context.Context, s server) (*inventory, error) {
	output, err := ssh(ctx, s.SSH, "sudo -n /usr/local/bin/infra inventory --json", 30*time.Second)
	if err != nil {
		return nil, err
	}
	var data inventory
	if json.Unmarshal([]byte(output), &data) != nil || data.Sites == nil || data.Resources.MemoryTotal <= 0 || data.Resources.DiskTotal <= 0 {
		return nil, errors.New("invalid inventory from server")
	}
	return &data, nil
}

func filterSites(sites []site, domain string) []site {
	if domain == "" {
		return sites
	}
	var matches []site
	for _, s := range sites {
		if domain == s.Domain || slices.Contains(s.Aliases, domain) {
			matches = append(matches, s)
		}
	}
	return matches
}

func (m *model) refresh() tea.Cmd {
	if m.cancel != nil {
		m.cancel()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	m.cancel = cancel
	m.request++
	m.loading = true
	m.problem = ""
	id, name, registryView := m.request, m.name, m.registry()
	return tea.Batch(m.spinner.Tick, func() tea.Msg {
		defer cancel()
		reply := result{id: id}
		if registryView {
			entries, err := loadRegistry()
			reply.servers = entries.list("", "")
			reply.err = err
		} else {
			reply.data, reply.err = fetch(ctx, name)
		}
		return reply
	})
}

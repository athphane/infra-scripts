package main

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

func TestSiteCards(t *testing.T) {
	m := sample()
	s := &m.data.Sites[0]
	s.Laravel = true
	s.Backend = "listening"
	s.Scheduler = "Configured · cron active"
	s.Nightwatch = &nightwatchAgent{State: "RUNNING", Endpoint: "127.0.0.1:2407"}
	s.Certificate = "expires 2027-08-01 (90 days)"
	for _, size := range [][2]int{{160, 24}, {80, 24}, {55, 18}, {32, 11}} {
		m.width, m.height = size[0], size[1]
		screen := ansi.Strip(m.screen())
		for _, line := range strings.Split(screen, "\n") {
			if ansi.StringWidth(line) > m.width {
				t.Fatalf("overflow on %v: %q", size, line)
			}
		}
		for _, want := range []string{"example.com", "Scheduler cron active", "Nightwatch running", "Workers none"} {
			if !strings.Contains(screen, want) {
				t.Errorf("missing %q on %v", want, size)
			}
		}
	}
}

func TestCardWarnings(t *testing.T) {
	m := sample()
	s := &m.data.Sites[0]
	s.Laravel = true
	s.Scheduler = "Configured · cron inactive"
	s.Nightwatch = &nightwatchAgent{State: "STOPPED"}
	running := 1
	s.Workers = []worker{{Expected: 2, Running: &running}}
	screen := ansi.Strip(m.screen())
	for _, want := range []string{"! Scheduler cron inactive", "! Nightwatch stopped", "! Workers 1/2"} {
		if !strings.Contains(screen, want) {
			t.Errorf("missing %q in %s", want, screen)
		}
	}
	s.Nightwatch = nil
	s.WorkersError = "unavailable"
	if !strings.Contains(ansi.Strip(m.screen()), "? Nightwatch unknown") {
		t.Error("unavailable Supervisor reported as absent")
	}
}

func TestCardScroll(t *testing.T) {
	m := sample()
	m.width, m.height = 60, 16
	m.data.Sites = []site{
		{Domain: "example.com", Type: "static"},
		{Domain: "api.example.com", Laravel: true, PHP: "8.4", Nightwatch: &nightwatchAgent{State: "RUNNING"}},
		{Domain: "docs.example.com", Type: "proxy", Backend: "listening"},
	}
	for i, s := range m.data.Sites {
		m.cursor = i
		screen := ansi.Strip(m.screen())
		if strings.Count(screen, "❯ ") != 1 || !strings.Contains(screen, "❯ "+s.Domain) || strings.Count(screen, "╭") != strings.Count(screen, "╰") {
			t.Fatal(screen)
		}
	}
	m.cursor = 0
	m.search.SetValue("docs.")
	if screen := ansi.Strip(m.screen()); strings.Contains(screen, "Nightwatch") || !strings.Contains(screen, "❯ docs.example.com") {
		t.Fatal(screen)
	}
}

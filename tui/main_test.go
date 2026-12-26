package main

import (
	"errors"
	"fmt"
	"strings"
	"testing"

	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

func sample() *model {
	data := &inventory{
		Resources: resources{CPU: 42, Memory: 3, MemoryTotal: 4, Disk: 8, DiskTotal: 10},
		Services:  map[string]string{"nginx": "active"},
		Sites:     []site{{Domain: "example.com", Aliases: []string{"www.example.com"}, PHP: "8.4"}},
	}
	return &model{name: "web", data: data, width: 100, height: 24, search: textinput.New()}
}

func TestRefresh(t *testing.T) {
	m := sample()
	m.request = 2
	m.details = true
	m.apply(result{id: 1, err: errors.New("late")})
	if m.problem != "" {
		t.Fatal("late result replaced current view")
	}
	next := sample().data
	next.Sites = append([]site{{Domain: "api.example.com"}}, next.Sites...)
	m.apply(result{id: 2, data: next})
	if !m.details || m.cursor != 1 {
		t.Fatal("lost selected domain on refresh")
	}
	m.apply(result{id: 2, err: errors.New("offline")})
	if !strings.Contains(m.screen(), "Stale snapshot") {
		t.Fatal("missing stale warning")
	}
}

func TestNavigation(t *testing.T) {
	m := sample()
	m.search.SetValue("WWW")
	if len(m.matches()) != 1 {
		t.Fatal("alias not searchable")
	}
	m.Update(tea.KeyPressMsg{Code: tea.KeyEnter})
	if !m.details {
		t.Fatal("expected details")
	}
	m.Update(tea.KeyPressMsg{Code: tea.KeyEsc})
	m.Update(tea.KeyPressMsg{Code: tea.KeyEsc})
	if m.details || m.search.Value() != "" || m.registry() {
		t.Fatal("back navigation skipped a level")
	}
}

func TestLayout(t *testing.T) {
	m := sample()
	for i := range 50 {
		m.data.Sites = append(m.data.Sites, site{Domain: fmt.Sprintf("site-%d.example.com", i)})
	}
	m.cursor = 50
	for _, size := range [][2]int{{32, 11}, {64, 18}, {80, 24}, {120, 30}} {
		m.width, m.height = size[0], size[1]
		screen := ansi.Strip(m.screen())
		lines := strings.Split(screen, "\n")
		if len(lines) != m.height || !strings.Contains(screen, "site-49") {
			t.Fatalf("%v: selected site missing or overflow\n%s", size, screen)
		}
		for _, line := range lines {
			if ansi.StringWidth(line) > m.width {
				t.Fatalf("wrapped row %q", line)
			}
		}
	}
}

func TestRemoteControls(t *testing.T) {
	m := sample()
	m.data.Sites[0].Domain = "example.com\x1b]52;c;test\a\n"
	if strings.Contains(m.screen(), "\x1b]52") {
		t.Fatal("remote escape sequence reached terminal")
	}
	count := 1
	s := site{Workers: []worker{{Running: &count, Expected: 2}}}
	if s.workers() != "! 1/2" {
		t.Fatal("missing worker warning")
	}
	s.Workers[0].Running = nil
	if s.workers() != "unknown" {
		t.Fatal("missing worker status treated as a count")
	}
}

package main

import (
	"strings"

	lip "charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
)

// Keep absent features neutral and make failures readable without color.
func indicator(name, value string, healthy bool) string {
	switch value {
	case "", "—", "No user entry":
		return dim.Render("○ " + name + " none")
	case "unknown", "Unknown":
		return warning.Render("? " + name + " unknown")
	}
	if healthy {
		return accent.Render("● ") + name + " " + accent.Render(safe(value))
	}
	return warning.Render("! " + name + " " + safe(value))
}

func (s site) features() []string {
	var items []string
	if s.Laravel {
		cron := strings.TrimPrefix(s.Scheduler, "Configured · ")
		items = append(items, indicator("Scheduler", cron, s.Scheduler == "Configured · cron active"))

		state := ""
		if s.Nightwatch != nil {
			state = strings.ToLower(s.Nightwatch.State)
		} else if s.WorkersError != "" {
			state = "unknown"
		}
		items = append(items, indicator("Nightwatch", state, state == "running"))
	}
	if s.Laravel || len(s.Workers) > 0 || s.WorkersError != "" {
		workers := s.workers()
		count, mismatch := strings.CutPrefix(workers, "! ")
		items = append(items, indicator("Workers", count, !mismatch))
	}
	return items
}

func (s site) card(width, height int, selected bool) []string {
	border := line
	marker := "  "
	title := lip.NewStyle().Bold(true)
	if selected {
		border = violet
		marker = label.Render("❯ ")
		title = label
	}

	inner := width - 4
	domain := safe(s.Domain)

	// Move metadata to the next line before shortening the domain.
	room := inner - lip.Width(marker) - lip.Width(domain) - 2

	runtime := s.runtime()
	if s.Laravel {
		runtime = "Laravel · " + runtime
	}
	meta := dim.Render(safe(runtime))
	items := s.features()
	if s.Backend != "" && s.Backend != "—" {
		backend := indicator("Backend", s.Backend, s.Backend == "listening")
		if lip.Width(meta)+3+lip.Width(backend) <= room {
			meta += "   " + backend
		} else {
			items = append(items, backend)
		}
	}

	if s.Certificate != "" {
		cert := dim.Render("TLS " + safe(s.Certificate))
		expired := strings.HasPrefix(s.Certificate, "expired")
		if expired {
			cert = warning.Render("! TLS " + safe(s.Certificate))
		}
		fits := lip.Width(strings.Join(items, "   "))+3+lip.Width(cert) <= inner
		if !s.Laravel || expired || fits {
			items = append(items, cert)
		}
	}

	if lip.Width(meta) > room {
		items = append(items, meta)
		meta = ""
	}
	name := marker + title.Render(ansi.Truncate(domain, inner-lip.Width(marker), "…"))
	lines := []string{name + strings.Repeat(" ", inner-lip.Width(name)-lip.Width(meta)) + meta}

	// Wrap between indicators so the state stays next to its label.
	row := ""
	for _, item := range items {
		if row != "" && lip.Width(row)+3+lip.Width(item) > inner {
			lines = append(lines, row)
			row = ""
		}
		if row != "" {
			row += "   "
		}
		row += ansi.Truncate(item, inner, "…")
	}
	if row != "" {
		lines = append(lines, row)
	}

	if len(lines)+2 > height {
		return lines[:min(len(lines), max(1, height))]
	}
	panel := lip.NewStyle().Width(width).Padding(0, 1).Border(lip.RoundedBorder()).BorderForeground(border)
	return strings.Split(panel.Render(strings.Join(lines, "\n")), "\n")
}

func (m *model) siteCards(rows []int, width, height int) []string {
	render := func(pos int) []string {
		return m.data.Sites[rows[pos]].card(width, height, pos == m.cursor)
	}

	// Reserve the selected card first. Only add neighbors that fit in full.
	lines := render(m.cursor)
	start := m.cursor
	fillAbove := func(target int) {
		for start > 0 && len(lines) < target {
			prev := render(start - 1)
			if len(prev)+len(lines) > height {
				break
			}
			lines = append(prev, lines...)
			start--
		}
	}

	fillAbove(height / 2)
	for pos := m.cursor + 1; pos < len(rows); pos++ {
		next := render(pos)
		if len(lines)+len(next) > height {
			break
		}
		lines = append(lines, next...)
	}

	// At the bottom of the list, use any remaining space above the selection.
	fillAbove(height)
	return lines
}

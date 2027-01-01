package main

import (
	"fmt"
	"sort"
	"strings"
	"unicode"

	tea "charm.land/bubbletea/v2"
	lip "charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
)

var (
	mint      = lip.Color("#65E5BA")
	violet    = lip.Color("#B6A1FF")
	amber     = lip.Color("#FFBB75")
	muted     = lip.Color("#8994AE")
	line      = lip.Color("#454C68")
	dim       = lip.NewStyle().Foreground(muted)
	accent    = lip.NewStyle().Foreground(mint).Bold(true)
	warning   = lip.NewStyle().Foreground(amber)
	label     = lip.NewStyle().Foreground(violet).Bold(true)
	highlight = lip.NewStyle().Background(lip.Color("#323254")).Foreground(lip.Color("#F2EFFF")).Bold(true)
)

// Inventory values may come from a remote machine. Strip controls before styling.
func safe(value string) string {
	return strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return ' '
		}
		return r
	}, value)
}

func cell(value string, width int) string {
	return lip.NewStyle().Width(width).Render(ansi.Truncate(safe(value), width, "…"))
}

func meter(title string, percent float64, width int) string {
	size := width - 13
	filled := min(size, max(0, int(percent*float64(size)/100+0.5)))
	style := accent
	if percent >= 85 {
		style = warning
	}
	bar := style.Render(strings.Repeat("━", filled)) + dim.Render(strings.Repeat("─", size-filled))
	return fmt.Sprintf("%-4s %s %4.0f%%", title, bar, percent)
}

func (m *model) metrics(width int) []string {
	r := m.data.Resources
	ram := 100 * r.Memory / r.MemoryTotal
	disk := 100 * r.Disk / r.DiskTotal
	if width < 68 || m.height < 18 {
		return []string{accent.Render(fmt.Sprintf("CPU %.0f%%   RAM %.0f%%   Disk %.0f%%", r.CPU, ram, disk))}
	}
	w := (width - 10) / 3
	meters := strings.Join([]string{meter("CPU", r.CPU, w), meter("RAM", ram, w), meter("Disk", disk, w)}, "   ")
	hours := r.Uptime / 3600
	const gib = 1 << 30
	usage := fmt.Sprintf(
		"Up %dd %dh   ·   %.1f / %.1f GiB RAM   ·   %.1f / %.1f GiB disk",
		hours/24, hours%24, r.Memory/gib, r.MemoryTotal/gib, r.Disk/gib, r.DiskTotal/gib,
	)

	var names []string
	for name := range m.data.Services {
		names = append(names, name)
	}
	sort.Strings(names)
	var services []string
	for _, name := range names {
		state := m.data.Services[name]
		if state == "active" {
			services = append(services, accent.Render("● ")+safe(name))
		} else {
			services = append(services, warning.Render("○ "+safe(name)+" "+safe(state)))
		}
	}
	if m.data.Services == nil {
		services = []string{"Service status unavailable"}
	} else if len(names) == 0 {
		services = []string{"No matching services"}
	}
	panel := lip.NewStyle().Border(lip.RoundedBorder()).BorderForeground(line).Width(width).Padding(0, 1)
	box := panel.Render(meters + "\n" + dim.Render(ansi.Truncate(usage, width-4, "…")))
	return append(strings.Split(box, "\n"), strings.Join(services, "   "), "")
}

func (s site) workers() string {
	if s.WorkersError != "" {
		return "unknown"
	}
	if len(s.Workers) == 0 {
		return "—"
	}
	running, expected := 0, 0
	for _, group := range s.Workers {
		if group.Running == nil {
			return "unknown"
		}
		running += *group.Running
		expected += group.Expected
	}
	prefix := ""
	if running != expected {
		prefix = "! "
	}
	return fmt.Sprintf("%s%d/%d", prefix, running, expected)
}

func (s site) runtime() string {
	if s.PHP != "" {
		return "PHP " + s.PHP
	}
	return s.Type
}

func (s site) info() []string {
	path := s.Path
	if path == "" {
		path = s.Upstream
	}
	runtime := s.runtime()
	if s.Laravel {
		runtime += " · Laravel"
	}
	lines := []string{accent.Render(safe(s.Domain)), ""}
	fields := [][2]string{
		{"Aliases", strings.Join(s.Aliases, ", ")}, {"Application", path}, {"Owner", s.User},
		{"Runtime", runtime}, {"Exposure", s.Exposure}, {"Backend", s.Backend},
		{"Certificate", s.Certificate}, {"Scheduler", s.Scheduler}, {"Workers", s.workers()},
	}
	if a := s.Nightwatch; a != nil {
		fields = append(fields, [2]string{"Nightwatch", strings.TrimSpace(a.State + " " + a.Endpoint)})
	}
	for _, field := range fields {
		if field[1] != "" {
			lines = append(lines, dim.Render(cell(field[0], 14))+safe(field[1]))
		}
	}
	for _, group := range s.Workers {
		count := "?"
		if group.Running != nil {
			count = fmt.Sprint(*group.Running)
		}
		lines = append(lines, fmt.Sprintf("  %s  %s/%d", safe(group.Name), count, group.Expected))
	}
	return lines
}

func (m *model) row(i, width int) string {
	if m.registry() {
		name, group, host := "SERVER", "GROUP", "SSH DESTINATION"
		if i >= 0 {
			s := m.servers[i]
			name, group, host = s.Name, s.Group, s.SSH
		}
		if width < 48 {
			return cell(name, width/2) + "  " + safe(host)
		}
		return cell(name, width/3) + "  " + cell(group, width/4) + "  " + safe(host)
	}
	domain, runtime, backend, workers, scheduler := "SITE", "RUNTIME", "BACKEND", "WORKERS", "SCHEDULER"
	if i >= 0 {
		s := m.data.Sites[i]
		domain, runtime, backend, workers, scheduler = s.Domain, s.runtime(), s.Backend, s.workers(), s.Scheduler
	}
	tail := "  " + cell(workers, 9)
	if width >= 42 {
		tail = "  " + cell(backend, 10) + tail
	}
	if width >= 58 {
		tail = "  " + cell(runtime, 9) + tail
	}
	if width >= 76 {
		tail += "  " + cell(scheduler, 16)
	}
	return cell(domain, width-lip.Width(tail)) + tail
}

func (m *model) table(rows []int, width, height int) []string {
	if len(rows) == 0 {
		switch {
		case m.search.Value() != "":
			return []string{"No matches. Press Esc to clear the filter."}
		case m.loading || m.problem != "":
			return nil
		case m.registry():
			return []string{label.Render("Add your first server"), "", "Press " + accent.Render("a") + " to register an SSH alias or user@host.", dim.Render("Uses your existing SSH configuration.")}
		default:
			return []string{"No enabled managed sites"}
		}
	}
	if m.details {
		info := m.data.Sites[rows[m.cursor]].info()
		start := min(m.offset, max(0, len(info)-height))
		return info[start:]
	}
	lines := []string{dim.Render("   " + m.row(-1, width-3))}
	height = max(1, height-1)
	start := max(0, min(m.cursor-height/2, len(rows)-height))
	for pos := start; pos < min(len(rows), start+height); pos++ {
		row := m.row(rows[pos], width-3)
		if pos == m.cursor {
			row = highlight.Width(width).Render(ansi.Truncate(" ❯ "+row, width, "…"))
		} else {
			row = "   " + row
		}
		lines = append(lines, row)
	}
	return lines
}

func countLabel(n int, noun string) string {
	if n != 1 {
		noun += "s"
	}
	return fmt.Sprintf("%d %s", n, noun)
}

func (m *model) screen() string {
	if m.width < 32 || m.height < 11 || (m.form != nil && m.height < 16) {
		return "Enlarge terminal · Ctrl+C quit"
	}
	w := m.width - 4
	title, keys := "Servers", "↵ inspect   o connect   a add   g fleet menu"
	if !m.registry() {
		title = m.name
		keys = "↵ details   o connect   esc back"
		if m.local {
			title = m.hostname
			keys = "↵ details   o site menu   g server menu"
		}
	}
	rows := m.matches()
	status := countLabel(len(rows), "server")
	if m.loading {
		status = m.spinner.View() + " Loading"
	} else if m.problem != "" {
		status = "Check failed"
	} else if !m.registry() {
		status = countLabel(len(rows), "site")
		if w >= 48 {
			status += " · " + m.updated.Format("15:04:05")
		}
	}
	badge := lip.NewStyle().Bold(true).Background(violet).Foreground(lip.Color("#17182B")).Render(" INFRA ")
	heading := badge + "   " + label.Render(ansi.Truncate(safe(title), max(4, w-len(status)-12), "…"))
	gap := max(1, w-lip.Width(heading)-lip.Width(status))
	rule := lip.NewStyle().Foreground(line).Render(strings.Repeat("─", w))
	lines := []string{heading + strings.Repeat(" ", gap) + dim.Render(status), rule}
	if m.form != nil {
		lines = append(lines, label.Render("Register server"))
		lines = append(lines, strings.Split(m.form.View(), "\n")...)
		keys = "esc cancel"
	} else {
		if m.problem != "" {
			problem := safe(m.problem)
			if m.data == nil && m.height >= 16 {
				wrapped := strings.Split(ansi.Wrap(problem, w, ""), "\n")
				for _, part := range wrapped[:min(3, len(wrapped))] {
					lines = append(lines, warning.Render(part))
				}
				if m.name != "" {
					lines = append(lines, accent.Render("Press o for interactive SSH."))
				}
			} else {
				lines = append(lines, warning.Render(problem))
			}
			if m.data != nil {
				lines = append(lines, warning.Render("Stale snapshot · "+m.updated.Format("15:04:05")))
			}
		}
		if m.data != nil && !m.details {
			lines = append(lines, m.metrics(w)...)
		}
		if m.search.Focused() || m.search.Value() != "" {
			lines = append(lines, m.search.View())
		}
		if m.search.Focused() {
			keys = "↵ apply   esc clear"
		} else {
			if m.details {
				keys = "esc back   ↑↓ sites   pgup/dn scroll   o open"
			}
			keys += "   / filter   r refresh   q quit"
		}
		lines = append(lines, m.table(rows, w, m.height-len(lines)-2)...)
	}
	footer := strings.Split(ansi.Wrap(keys, w, ""), "\n")
	if len(footer) > 1 && len(lines)+len(footer)+1 > m.height {
		footer = footer[:1]
	}
	limit := m.height - 1 - len(footer)
	lines = lines[:min(len(lines), limit)]
	for len(lines) < limit {
		lines = append(lines, "")
	}
	lines = append(lines, rule)
	for _, part := range footer {
		lines = append(lines, dim.Render(part))
	}
	for i, value := range lines {
		lines[i] = "  " + ansi.Truncate(value, w, "…")
	}
	return strings.Join(lines, "\n")
}

func (m *model) View() tea.View {
	view := tea.NewView(m.screen())
	view.AltScreen = true
	return view
}

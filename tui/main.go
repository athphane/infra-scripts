package main

import (
	"os"
	"os/exec"
	"strings"
	"time"

	"charm.land/bubbles/v2/spinner"
	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/huh/v2"
)

type model struct {
	name, hostname                string
	local                         bool
	servers                       []server
	data                          *inventory
	width, height, cursor, offset int
	request                       int
	cancel                        func()
	loading, details              bool
	problem                       string
	updated                       time.Time
	spinner                       spinner.Model
	search                        textinput.Model
	form                          *huh.Form
}

type returned struct{ err error }
type refreshDue int

func (m *model) registry() bool { return !m.local && m.name == "" }

func (m *model) matches() []int {
	query := strings.ToLower(m.search.Value())
	var indices []int
	include := func(i int, fields ...string) {
		if strings.Contains(strings.ToLower(strings.Join(fields, " ")), query) {
			indices = append(indices, i)
		}
	}
	if m.registry() {
		for i, s := range m.servers {
			include(i, s.Name, s.Group, s.SSH)
		}
	} else if m.data != nil {
		for i, s := range m.data.Sites {
			include(i, s.Domain, strings.Join(s.Aliases, " "))
		}
	}
	return indices
}

func (m *model) reset() {
	m.search.Blur()
	m.search.Reset()
	m.cursor = 0
	m.details = false
}

func (m *model) Init() tea.Cmd { return m.refresh() }

func (m *model) launch(args ...string) tea.Cmd {
	if m.cancel != nil {
		m.cancel()
	}
	m.request++
	m.loading = false
	return tea.ExecProcess(exec.Command("/proc/self/exe", args...), func(err error) tea.Msg { return returned{err} })
}

func (m *model) apply(reply result) tea.Cmd {
	if reply.id != m.request {
		return nil
	}
	m.loading = false
	if reply.err != nil {
		m.problem = reply.err.Error()
		return nil
	}
	// Keep the same target selected if a refresh changes row positions.
	current := m.matches()
	selected := ""
	if len(current) > 0 {
		selected = m.key(current[m.cursor])
	}
	if m.registry() {
		m.servers = reply.servers
	} else {
		m.data = reply.data
	}
	m.updated = time.Now()
	m.cursor = 0
	keepDetails := m.details
	m.details = false
	for position, index := range m.matches() {
		if m.key(index) == selected {
			m.cursor = position
			m.details = keepDetails
			break
		}
	}
	if m.registry() {
		return nil
	}
	return tea.Tick(15*time.Second, func(time.Time) tea.Msg { return refreshDue(reply.id) })
}

func (m *model) key(index int) string {
	if m.registry() {
		return m.servers[index].Name
	}
	return m.data.Sites[index].Domain
}

func (m *model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch event := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = event.Width, event.Height
		m.search.SetWidth(max(5, event.Width-12))
	case result:
		return m, m.apply(event)
	case refreshDue:
		if int(event) == m.request {
			return m, m.refresh()
		}
	case returned:
		if event.err != nil {
			m.problem = event.err.Error()
			return m, nil
		}
		return m, m.refresh()
	case spinner.TickMsg:
		if m.loading {
			var cmd tea.Cmd
			m.spinner, cmd = m.spinner.Update(event)
			return m, cmd
		}
	}
	key, pressed := msg.(tea.KeyPressMsg)
	if pressed && key.String() == "ctrl+c" {
		return m, tea.Quit
	}
	if m.form != nil {
		if pressed && key.String() == "esc" {
			m.form = nil
			return m, nil
		}
		_, cmd := m.form.Update(msg)
		if m.form.State == huh.StateCompleted {
			form := m.form
			m.form = nil
			group := strings.TrimSpace(form.GetString("group"))
			if group == "" {
				group = "default"
			}
			m.reset()
			name := strings.TrimSpace(form.GetString("name"))
			host := strings.TrimSpace(form.GetString("host"))

			return m, func() tea.Msg {
				return returned{editServer(server{Name: name, SSH: host, Group: group}, false)}
			}
		}
		return m, cmd
	}
	if m.search.Focused() {
		if pressed {
			switch key.String() {
			case "esc":
				m.reset()
				return m, nil
			case "enter":
				m.search.Blur()
				return m, nil
			}
		}
		var cmd tea.Cmd
		m.search, cmd = m.search.Update(msg)
		m.cursor = 0
		return m, cmd
	}
	if !pressed {
		return m, nil
	}
	rows := m.matches()
	switch key.String() {
	case "q":
		return m, tea.Quit
	case "esc", "left":
		switch {
		case m.details:
			m.details = false
		case m.search.Value() != "":
			m.reset()
		case m.name != "":
			name := m.name
			m.name = ""
			m.data = nil
			m.reset()
			for i, s := range m.servers {
				if s.Name == name {
					m.cursor = i
				}
			}
			return m, m.refresh()
		default:
			return m, tea.Quit
		}
	case "pgdown", "pgup":
		if m.details {
			step := max(1, m.height-8)
			if key.String() == "pgup" {
				step = -step
			}
			m.offset = max(0, min(m.offset+step, len(m.data.Sites[rows[m.cursor]].info())-1))
		}
	case "down", "j":
		m.offset = 0
		m.cursor = max(0, min(len(rows)-1, m.cursor+1))
	case "up", "k":
		m.offset = 0
		m.cursor = max(0, m.cursor-1)
	case "/":
		m.details = false
		return m, m.search.Focus()
	case "r":
		return m, m.refresh()
	case "g":
		return m, m.launch("menu")
	case "a":
		if m.registry() {
			m.form = huh.NewForm(huh.NewGroup(
				huh.NewInput().Key("name").Title("Server name"),
				huh.NewInput().Key("host").Title("SSH alias or user@host"),
				huh.NewInput().Key("group").Title("Group").Placeholder("default"),
			)).WithWidth(min(60, m.width-4))
			return m, m.form.Init()
		}
	case "o":
		if m.name != "" {
			return m, m.launch("remote", m.name)
		}
		if m.registry() && len(rows) > 0 {
			return m, m.launch("remote", m.key(rows[m.cursor]))
		}
		if m.local && len(rows) > 0 {
			return m, m.launch("site", "--interactive", "--", m.key(rows[m.cursor]))
		}
	case "enter", "right":
		if len(rows) > 0 {
			if !m.registry() {
				m.offset = 0
				m.details = !m.details
				return m, nil
			}
			m.name = m.key(rows[m.cursor])
			m.reset()
			return m, m.refresh()
		}
	}
	return m, nil
}

func dashboard() error {
	hostname, _ := os.Hostname()
	m := &model{

		local:    os.Geteuid() == 0,
		hostname: hostname,
		spinner:  spinner.New(spinner.WithSpinner(spinner.Dot)),
		search:   textinput.New(),
	}
	m.search.Prompt = " / "
	m.search.Placeholder = "Filter…"
	_, err := tea.NewProgram(m).Run()
	if m.cancel != nil {
		m.cancel()
	}
	return err
}

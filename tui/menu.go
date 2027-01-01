package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"

	"charm.land/bubbles/v2/viewport"
	tea "charm.land/bubbletea/v2"
	"charm.land/huh/v2"
)

type reader struct{ view viewport.Model }

func (r reader) Init() tea.Cmd { return nil }
func (r reader) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch event := msg.(type) {
	case tea.WindowSizeMsg:
		r.view.SetWidth(event.Width)
		r.view.SetHeight(max(1, event.Height-1))
	case tea.KeyPressMsg:
		switch event.String() {
		case "q", "enter", "ctrl+c", "esc":
			return r, tea.Quit
		}
	}
	var cmd tea.Cmd
	r.view, cmd = r.view.Update(msg)
	return r, cmd
}
func (r reader) View() tea.View {
	view := tea.NewView(r.view.View() + "\n" + dim.Render(" ↑↓ scroll   q back"))
	view.AltScreen = true
	return view
}

func page(content string) error {
	v := viewport.New()
	v.SoftWrap = true
	v.SetContent(cleanText(content))
	_, err := tea.NewProgram(reader{v}).Run()
	return err
}

func choose(title string, choices []string) (string, error) {
	if !terminal() {
		return "", errors.New("interactive action requires a terminal")
	}
	var answer string
	options := huh.NewOptions(choices...)
	options = append(options, huh.NewOption("Back", ""))
	err := huh.NewSelect[string]().Title(cleanText(title)).Options(options...).Value(&answer).Run()
	if err != nil || answer == "" {
		return "", cancelled
	}
	return answer, nil
}

func confirm(title string) error {
	if !terminal() {
		return errors.New("confirmation requires a terminal")
	}
	var answer string
	err := huh.NewSelect[string]().Title(cleanText(title)).Options(
		huh.NewOption("Cancel", "no"),
		huh.NewOption("Confirm and run", "yes"),
	).Value(&answer).Run()
	if err != nil || answer != "yes" {
		return cancelled
	}
	return nil
}

func actionMenu() error {
	if !terminal() {
		return errors.New("menu requires a terminal")
	}
	if os.Geteuid() != 0 {
		return fleetMenu()
	}
	action, err := choose("Server", []string{"Monitoring report", "Save baseline", "Create site", "Create MySQL database", "Server diagnostics"})
	if err != nil {
		return err
	}
	switch action {
	case "Monitoring report":
		data, err := localInventory(context.Background())
		if err != nil {
			return err
		}
		return page(monitoring(data.Sites))
	case "Save baseline":
		current, err := snapshot("/")
		if err != nil {
			return err
		}
		changes, err := compare(stateDir(), current)
		if err != nil {
			return err
		}
		if err := page(changes); err != nil {
			return err
		}
		if err := confirm(fmt.Sprintf("Replace the configuration baseline with this snapshot (%d files)?", len(current))); err != nil {
			return err
		}
		return saveBaseline(stateDir(), current)
	default:
		return runFromMenu(site{}, action, "")
	}
}

func fleetMenu() error {
	entries, err := loadRegistry()
	if err != nil {
		return err
	}
	if len(entries) == 0 {
		return page("No registered servers. Press a to register a server.")
	}
	var kind string
	err = huh.NewSelect[string]().Title("Fleet").Options(
		huh.NewOption("All sites", "sites"),
		huh.NewOption("All workers", "workers"),
		huh.NewOption("All schedules", "schedules"),
		huh.NewOption("All services", "services"),
		huh.NewOption("Fleet monitoring", "fleet"),
		huh.NewOption("Script versions", "versions"),
		huh.NewOption("Configuration drift", "drift"),
		huh.NewOption("Update dashboards", "update"),
		huh.NewOption("Back", ""),
	).Value(&kind).Run()
	if err != nil || kind == "" {
		return cancelled
	}

	group := ""
	if kind == "update" {
		choices := []string{"All servers"}
		for _, s := range entries.list("", "") {
			if !slices.Contains(choices, s.Group) {
				choices = append(choices, s.Group)
			}
		}
		scope, err := choose("Preview updates", choices)
		if err != nil {
			return err
		}
		if scope != "All servers" {
			group = scope
		}
	}
	err = runFleet(entries.list("", group), kind, "", false, page)
	if kind == "update" && !errors.Is(err, cancelled) {
		_, _ = choose("Report finished", []string{"Return to dashboard"})
	}
	return err
}

func siteMenu(s site) error {
	for {
		choices := []string{"Site and worker details", "Nginx access log", "Nginx error log"}
		if s.Type == "php" {
			choices = append(choices, "PHP error log")
		}
		if s.Laravel {
			choices = append(choices, "Laravel log", "Scheduled tasks", "Scheduler history", "Failed queue jobs")
		}
		if s.Nightwatch != nil && s.Nightwatch.Endpoint != "" {
			choices = append(choices, "Nightwatch connectivity", "Nightwatch log")
		}
		for _, g := range s.Workers {
			choices = append(choices, "Worker log · "+g.Name)
		}
		actions := siteActions(s)
		if len(actions) > 0 {
			choices = append(choices, "Manage site")
		}
		choice, err := choose(s.Domain, choices)
		if err != nil {
			return err
		}
		var text string
		switch choice {
		case "Site and worker details":
			text = report(&inventory{Sites: []site{s}}, "site", true)
		case "Nginx access log":
			text = logTail("/var/log/nginx/" + s.Domain + ".access.log")
		case "Nginx error log":
			text = logTail("/var/log/nginx/" + s.Domain + ".error.log")
		case "PHP error log", "Laravel log":
			text = applicationLog(s, choice)
		case "Nightwatch connectivity":
			text = artisan(s, "nightwatch:status")
		case "Nightwatch log":
			text = logTail("/var/log/supervisor/" + s.agentProgram() + ".log")
		case "Scheduled tasks":
			text = artisan(s, "schedule:list")
		case "Scheduler history":
			text = history(s)
		case "Failed queue jobs":
			text = artisan(s, "queue:failed")
		case "Manage site":
			action, err := choose(s.Domain, actions)
			if err != nil {
				return err
			}
			return runFromMenu(s, action, "")
		default:
			for _, g := range s.Workers {
				if g.Name == strings.TrimPrefix(choice, "Worker log · ") {
					err = workerLog(g)
				}
			}
			if err != nil && !errors.Is(err, cancelled) {
				return err
			}
			continue
		}
		if err = page(text); err != nil {
			return err
		}
	}
}

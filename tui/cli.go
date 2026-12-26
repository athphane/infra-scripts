package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"text/tabwriter"

	"github.com/charmbracelet/x/ansi"
	"github.com/charmbracelet/x/term"
	"github.com/spf13/cobra"
	"infra/tui/internal/tools"
)

var cancelled = errors.New("cancelled")

func terminal() bool { return term.IsTerminal(os.Stdin.Fd()) && term.IsTerminal(os.Stdout.Fd()) }

func scriptsDir() string {
	path, _ := os.Executable()
	return filepath.Join(filepath.Dir(path), "..", "scripts")
}

func cleanText(s string) string {
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		lines[i] = safe(line)
	}
	return strings.Join(lines, "\n")
}

func printJSON(value any) error {
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(value)
}

func main() {
	if len(os.Args) == 3 && os.Args[1] == "_log" && os.Geteuid() != 0 {
		fmt.Print(logTail(os.Args[2]))
		return
	}
	var err error
	if len(os.Args) > 1 && os.Args[1] == "_tool" {
		err = tools.Run(os.Args[2:])
	} else if len(os.Args) > 1 && os.Args[1] == "_deploy-report" {
		err = deployReport(os.Args[2:])
	} else {
		err = rootCommand().Execute()
	}
	if err == nil {
		return
	}
	if errors.Is(err, cancelled) && len(os.Args) > 1 && (os.Args[1] == "menu" || os.Args[1] == "site") {
		return
	}
	if errors.Is(err, cancelled) {
		os.Exit(130)
	}
	fmt.Fprintln(os.Stderr, safe(err.Error()))
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() > 0 {
		os.Exit(exit.ExitCode())
	}
	os.Exit(1)
}

func rootCommand() *cobra.Command {
	root := &cobra.Command{Use: "infra", Short: "Inspect and manage Ubuntu servers", SilenceUsage: true, SilenceErrors: true, Args: cobra.NoArgs}
	root.CompletionOptions.DisableDefaultCmd = true
	root.RunE = func(cmd *cobra.Command, args []string) error {
		if !terminal() {
			return errors.New("interactive mode requires a terminal. Try infra servers or sudo infra inventory")
		}
		return dashboard()
	}
	add := func(usage, help string, args cobra.PositionalArgs, run func(*cobra.Command, []string) error) *cobra.Command {
		c := &cobra.Command{Use: usage, Short: help, Args: args, RunE: run}
		root.AddCommand(c)
		return c
	}
	menu := add("menu", "Open management and fleet actions", cobra.NoArgs, func(_ *cobra.Command, _ []string) error { return actionMenu() })
	menu.Hidden = true
	servers := add("servers", "List registered servers", cobra.NoArgs, registryCommand)
	servers.Flags().Bool("json", false, "Print the registry as JSON")
	create := &cobra.Command{Use: "add NAME HOST", Args: cobra.ExactArgs(2), RunE: registryCommand}
	create.Flags().String("group", "default", "Server group")
	servers.AddCommand(create, &cobra.Command{Use: "remove NAME", Args: cobra.ExactArgs(1), RunE: registryCommand})
	inv := add("inventory", "Show resources, services and sites", cobra.NoArgs, reportCommand)
	inv.Flags().Bool("json", false, "Print a JSON snapshot")
	inv.Flags().String("server", "", "Fetch registered server inventory")
	single := add("site DOMAIN", "Show one site", cobra.ExactArgs(1), reportCommand)
	single.Flags().Bool("interactive", false, "Open site actions")
	add("failed DOMAIN", "List failed Laravel queue jobs", cobra.ExactArgs(1), reportCommand)
	add("history DOMAIN", "Show Laravel scheduler exits", cobra.ExactArgs(1), reportCommand)
	add("monitor", "Show backup ages and configuration drift", cobra.NoArgs, reportCommand)
	add("fleet HOST...", "Read monitoring reports over SSH", cobra.MinimumNArgs(1), reportCommand)
	reports := []struct {
		usage, help string
		args        cobra.PositionalArgs
	}{
		{"sites", "List enabled managed sites", cobra.NoArgs},
		{"workers [DOMAIN]", "Inspect managed Supervisor groups", cobra.MaximumNArgs(1)},
		{"schedules [DOMAIN]", "Inspect cron or list one site's Laravel tasks", cobra.MaximumNArgs(1)},
		{"services", "Show resources and loaded services", cobra.NoArgs},
		{"overview", "List sites across registered servers", cobra.NoArgs},
		{"find DOMAIN", "Find a domain or alias across registered servers", cobra.ExactArgs(1)},
		{"versions", "Compare dashboard revisions with origin/main", cobra.NoArgs},
		{"drift", "Compare server configurations with saved baselines", cobra.NoArgs},
		{"update", "Preview and confirm dashboard fast-forwards", cobra.NoArgs},
	}
	for _, spec := range reports {
		cmd := add(spec.usage, spec.help, spec.args, reportCommand)
		cmd.Flags().String("group", "", "Registered group")
		cmd.Flags().Bool("all", false, "All registered servers")
		switch cmd.Name() {
		case "versions", "drift", "update":
			cmd.Flags().String("server", "", "One registered server")
			cmd.MarkFlagsMutuallyExclusive("server", "group", "all")
			if cmd.Name() == "update" {
				cmd.Flags().Bool("dry-run", false, "Preview without updating")
				cmd.MarkFlagsOneRequired("server", "group", "all")
			}
		default:
			cmd.MarkFlagsMutuallyExclusive("group", "all")
		}
	}
	add("remote [NAME] [ACTION] [DOMAIN] [GROUP]", "Open a server or confirm one remote operation", cobra.MaximumNArgs(4), remoteCommand)
	manage := add("manage ACTION [DOMAIN] [GROUP]", "Confirm a server or site operation", cobra.RangeArgs(1, 3), func(_ *cobra.Command, args []string) error { return manageDirect(args) })
	manage.Long = "Available actions: " + strings.Join(slices.Sorted(maps.Keys(operations)), ", ")
	provision := add("provision NAME HOST GITHUB_USER LOGIN", "Provision a new Ubuntu server", cobra.ExactArgs(4), onboard)
	provision.Flags().String("group", "default", "Registry group")
	provision.Flags().Bool("web", false, "Install the web stack")
	provision.Flags().Bool("security-updates", false, "Enable automatic security updates")
	provision.Flags().Bool("dry-run", false, "Show the plan without connecting")
	provision.Flags().Bool("finish", false, "Only install the dashboard and register the administrator")
	return root
}

func enabled(c *cobra.Command, key string) bool {
	value, _ := c.Flags().GetBool(key)
	return value
}

func option(c *cobra.Command, key string) string {
	value, _ := c.Flags().GetString(key)
	return value
}

func workstation() error {
	if os.Geteuid() == 0 {
		return errors.New("run workstation commands without sudo")
	}
	return nil
}

func registryCommand(c *cobra.Command, args []string) error {
	if err := workstation(); err != nil {
		return err
	}
	switch c.Name() {
	case "add":
		return editServer(server{Name: args[0], SSH: args[1], Group: option(c, "group")}, false)
	case "remove":
		return editServer(server{Name: args[0]}, true)
	}
	entries, err := loadRegistry()
	if err != nil {
		return err
	}
	if enabled(c, "json") {
		return printJSON(entries)
	}
	if len(entries) == 0 {
		fmt.Println("No registered servers.")
		return nil
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 3, ' ', 0)
	fmt.Fprintln(w, "SERVER\tGROUP\tSSH DESTINATION")
	for _, s := range entries.list("", "") {
		fmt.Fprintf(w, "%s\t%s\t%s\n", s.Name, s.Group, s.SSH)
	}
	return w.Flush()
}

func remoteCommand(c *cobra.Command, args []string) error {
	if err := workstation(); err != nil {
		return err
	}
	if len(args) == 0 {
		return c.Root().RunE(c, nil)
	}
	entries, err := loadRegistry()
	if err != nil {
		return err
	}
	s, ok := entries[args[0]]
	if !ok {
		return errors.New("unknown server")
	}
	command := "sudo /usr/local/bin/infra"
	if len(args) > 1 {
		if err := validateOperation(args[1:]); err != nil {
			return err
		}
		fmt.Printf("Target: %s (%s)\n", s.Name, s.SSH)
		command += " manage " + strings.Join(args[1:], " ")
	}
	return interactive(exec.Command("ssh", "-t", "-oStrictHostKeyChecking=yes", "--", s.SSH, command))
}

func interactive(cmd *exec.Cmd) error {
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

func reportCommand(c *cobra.Command, args []string) error {
	name, group, host := c.Name(), option(c, "group"), option(c, "server")
	domain := ""
	if len(args) > 0 {
		domain = args[0]
	}
	if name == "services" && !c.Flags().Changed("all") && !c.Flags().Changed("group") {
		if os.Geteuid() != 0 {
			return errors.New("run with sudo to inspect server configuration")
		}
		stats, err := systemResources()
		if err != nil {
			return err
		}
		data := &inventory{Resources: stats, Services: services(c.Context())}
		fmt.Println(cleanText(report(data, name, false)))
		return nil
	}
	if name == "fleet" {
		var targets []server
		for _, host := range args {
			targets = append(targets, server{Name: host, SSH: host})
		}
		return fleetReport(targets, name, "", false)
	}
	for _, key := range []string{"server", "group", "all"} {
		if c.Flags().Changed(key) && option(c, key) == "" && !enabled(c, key) {
			return fmt.Errorf("invalid scope --%s", key)
		}
	}
	scoped := group != "" || host != "" || enabled(c, "all")
	if scoped || slices.Contains([]string{"overview", "find", "versions", "drift", "update"}, name) {
		if err := workstation(); err != nil {
			return err
		}
		entries, err := loadRegistry()
		if err != nil {
			return err
		}
		targets := entries.list(host, group)
		if len(targets) == 0 {
			return errors.New("no matching registered servers")
		}
		if name != "inventory" {
			return fleetReport(targets, name, domain, enabled(c, "dry-run"))
		}
		if !enabled(c, "json") {
			return errors.New("remote inventory requires --json")
		}
	}
	data, err := fetch(c.Context(), host)
	if err != nil {
		return err
	}
	if enabled(c, "json") {
		return printJSON(data)
	}
	data.Sites = filterSites(data.Sites, domain)
	if domain != "" && len(data.Sites) == 0 {
		return errors.New("unknown site")
	}
	if enabled(c, "interactive") {
		if len(data.Sites) != 1 {
			return errors.New("ambiguous site")
		}
		return siteMenu(data.Sites[0])
	}
	fmt.Println(cleanText(report(data, name, domain != "")))
	return nil
}

func report(data *inventory, kind string, explicit bool) string {
	var lines []string
	if kind == "inventory" || kind == "monitor" || kind == "services" {
		r := data.Resources
		const gib = 1 << 30
		host, _ := os.Hostname()
		lines = append(lines, fmt.Sprintf("INFRA   %s   up %dd %dh", host, r.Uptime/86400, r.Uptime/3600%24),
			fmt.Sprintf("CPU %.0f%%   Load %.2f   RAM %.1f/%.1f GiB   Disk / %.1f/%.1f GiB", r.CPU, r.Load[0], r.Memory/gib, r.MemoryTotal/gib, r.Disk/gib, r.DiskTotal/gib))
	}
	if kind == "inventory" || kind == "monitor" || kind == "services" || kind == "remote-services" {
		if data.Services == nil {
			lines = append(lines, "Service status unavailable")
		} else if len(data.Services) == 0 {
			lines = append(lines, "No matching loaded services")
		}
		for _, unit := range slices.Sorted(maps.Keys(data.Services)) {
			lines = append(lines, unit+"   "+data.Services[unit])
		}
		if kind == "services" || kind == "remote-services" {
			return strings.Join(lines, "\n")
		}
		lines = append(lines, "")
	}
	if len(data.Sites) == 0 {
		lines = append(lines, "No enabled managed sites")
	}
	var table strings.Builder
	w := tabwriter.NewWriter(&table, 0, 4, 3, ' ', 0)
	for i, s := range data.Sites {
		switch kind {
		case "workers", "site":
			if kind == "site" {
				lines = append(lines, ansi.Strip(strings.Join(s.info(), "\n")))
			} else {
				lines = append(lines, s.Domain+"   Workers "+s.workers())
			}
			if s.WorkersError != "" {
				lines = append(lines, s.WorkersError)
			}
			for _, g := range s.Workers {
				count := "?"
				if g.Running != nil {
					count = fmt.Sprint(*g.Running)
				}
				lines = append(lines, fmt.Sprintf("  %s   %s/%d   connection %s   queue %s", g.Name, count, g.Expected, g.Connection, g.Queue))
				lines = append(lines, g.Processes...)
			}
		case "schedules":
			lines = append(lines, fmt.Sprintf("%s   %s   history %t", s.Domain, s.Scheduler, s.History))
			if explicit && s.Laravel {
				lines = append(lines, artisan(s, "schedule:list"))
			}
		case "failed":
			lines = append(lines, s.Domain, artisan(s, "queue:failed"))
		case "history":
			lines = append(lines, s.Domain, "Scheduler process exits (UTC)", history(s))
		default:
			if i == 0 {
				fmt.Fprintln(w, "SITE\tTYPE\tBACKEND\tWORKERS\tSCHEDULER")
			}
			fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\n", safe(s.Domain), safe(s.runtime()), safe(s.Backend), s.workers(), safe(s.Scheduler))
		}
	}
	w.Flush()
	if table.Len() > 0 {
		lines = append(lines, strings.TrimSpace(table.String()))
	}
	if kind == "monitor" {
		lines = append(lines, "", monitoring(data.Sites))
	}
	return strings.Join(lines, "\n")
}

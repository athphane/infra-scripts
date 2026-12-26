package main

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/spf13/cobra"
)

//go:embed checkout.sh
var checkoutScript string

//go:embed upload.sh
var uploadScript string

//go:embed bootstrap.sh
var bootstrapScript string

func shellArgs(args ...string) string {
	quoted := make([]string, len(args))
	for i, arg := range args {
		quoted[i] = "'" + strings.ReplaceAll(arg, "'", "'\\''") + "'"
	}
	return strings.Join(quoted, " ")
}

type check struct {
	message   string
	revisions []string
	err       error
	matched   bool
}

var revisionPattern = regexp.MustCompile(`^[0-9a-f]{40}([0-9a-f]{24})?$`)

func checkServer(s server, kind, domain string) check {
	ctx := context.Background()
	switch kind {
	case "versions", "update":
		out, err := ssh(ctx, s.SSH, shellArgs("bash", "-c", checkoutScript, "infra"), 30*time.Second)
		if err != nil {
			return check{err: err}
		}
		revs := strings.Fields(out)
		if len(revs) != 2 || !revisionPattern.MatchString(revs[0]) || !revisionPattern.MatchString(revs[1]) {
			return check{err: errors.New("invalid version response")}
		}
		if revs[0] == revs[1] {
			return check{message: revs[0][:12] + "   current"}
		}
		return check{message: revs[0][:12] + " → " + revs[1][:12] + "   origin/main", revisions: revs}
	case "drift", "fleet":
		out, err := ssh(ctx, s.SSH, "sudo -n /usr/local/bin/infra monitor", 30*time.Second)
		if err != nil || kind == "fleet" {
			return check{message: out, err: err}
		}
		const marker = "\nCONFIGURATION\n"
		idx := strings.LastIndex(out, marker)
		if idx < 0 {
			return check{err: errors.New("missing configuration report")}
		}
		changes := out[idx+len(marker):]
		if changes == "" || strings.HasPrefix(changes, "Comparison unavailable.") || strings.HasPrefix(changes, "No baseline saved.") {
			return check{err: fmt.Errorf("drift unavailable: %s", changes)}
		}
		return check{message: changes}
	}
	data, err := remoteInventory(ctx, s)
	if err != nil {
		return check{err: err}
	}
	if kind == "services" {
		kind = "remote-services"
	}
	data.Sites = filterSites(data.Sites, domain)
	if domain != "" && len(data.Sites) == 0 {
		return check{}
	}
	return check{message: report(data, kind, false), matched: true}
}

func fleetReport(targets []server, kind, domain string, dry bool) error {
	return runFleet(targets, kind, domain, dry, func(text string) error {
		fmt.Println(text)
		return nil
	})
}

func runFleet(targets []server, kind, domain string, dry bool, display func(string) error) error {
	results := make([]check, len(targets))
	slots := make(chan struct{}, 5)
	var wg sync.WaitGroup
	for i, s := range targets {
		slots <- struct{}{}
		wg.Go(func() {
			defer func() { <-slots }()
			results[i] = checkServer(s, kind, domain)
		})
	}
	wg.Wait()
	var blocks []string
	pending := map[string][]string{}
	complete, matched := len(targets) > 0, false
	for i, r := range results {
		s := targets[i]
		if r.err != nil {
			complete = false
			r.message = r.err.Error()
		}
		if r.matched {
			matched = true
		}
		if len(r.revisions) > 0 {
			pending[s.SSH] = r.revisions
		}
		if r.message != "" {
			title := s.Name
			if s.Name != s.SSH {
				title += " (" + s.SSH + ")"
			}
			blocks = append(blocks, "── "+safe(title)+" ──\n"+cleanText(r.message))
		}
	}
	if len(blocks) > 0 {
		if err := display(strings.Join(blocks, "\n\n")); err != nil {
			return err
		}
	}
	if domain != "" && !matched {
		return errors.New("no matching site in available reports")
	}
	if !complete {
		if kind == "update" {
			return errors.New("incomplete preview. No updates started")
		}
		return errors.New("incomplete fleet report")
	}
	if kind != "update" || dry || len(pending) == 0 {
		return nil
	}
	if err := confirm(fmt.Sprintf("Fast-forward %d dashboard checkouts to the revisions above?", len(pending))); err != nil {
		return err
	}
	for _, s := range targets {
		revs, ok := pending[s.SSH]
		if !ok {
			continue
		}
		delete(pending, s.SSH)
		cmd := shellArgs("bash", "-c", checkoutScript, "infra", revs[0], revs[1])
		out, err := ssh(context.Background(), s.SSH, cmd, 5*time.Minute)
		if err != nil {
			return err
		}
		if out != revs[1] {
			return fmt.Errorf("verify the checkout on %s before retrying", s.SSH)
		}
		fmt.Printf("Verified %s at %s\n", s.SSH, out[:12])
	}
	return nil
}

func git(args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = filepath.Dir(scriptsDir())
	raw, err := cmd.Output()
	if err != nil {
		return "", errors.New("cannot prepare published main. Check origin and fetch main")
	}
	return strings.TrimSpace(string(raw)), nil
}

func stage(host, bundle, revision, origin, mode string, args []string) error {
	flags := []string{"-oStrictHostKeyChecking=yes", "-oControlPath=none", "-oForwardAgent=no"}
	if mode == "dashboard" {
		flags = append(flags, "-oPreferredAuthentications=publickey", "-oPasswordAuthentication=no")
	}
	stream, err := os.Open(bundle)
	if err != nil {
		return err
	}
	defer stream.Close()
	upload := exec.Command("ssh", append(flags, "-T", "--", host, shellArgs("bash", "-c", uploadScript))...)
	upload.Stdin = stream
	upload.Stderr = os.Stderr
	raw, err := upload.Output()
	dir := strings.TrimSpace(string(raw))
	if err != nil || !regexp.MustCompile(`^\.infra-bootstrap\.[a-zA-Z0-9]{10}$`).MatchString(dir) {
		return fmt.Errorf("bundle upload failed for %s", host)
	}
	command := shellArgs(append([]string{"bash", "-c", bootstrapScript, "infra", dir, revision, origin, mode}, args...)...)
	return interactive(exec.Command("ssh", append(flags, "-t", "--", host, command)...))
}

func onboard(c *cobra.Command, args []string) error {
	if err := workstation(); err != nil {
		return err
	}
	name, host, github, login := args[0], args[1], args[2], args[3]
	entry := server{Name: name, SSH: host, Group: option(c, "group")}
	if err := entry.validate(); err != nil {
		return err
	}
	if !regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}$`).MatchString(github) || !accountPattern.MatchString(login) || login == "root" {
		return errors.New("invalid GitHub user or administrator login")
	}
	entries, err := loadRegistry()
	if err != nil {
		return err
	}
	if _, ok := entries[name]; ok {
		return errors.New("server already registered")
	}
	finish := enabled(c, "finish")
	params := []string{github, login}
	for _, flag := range []string{"web", "security-updates"} {
		if enabled(c, flag) {
			if finish {
				return errors.New("--finish skips provisioning. Omit provisioning flags")
			}
			params = append(params, "--"+flag)
		}
	}
	destination := host
	if _, address, ok := strings.Cut(host, "@"); ok {
		destination = address
	}
	entry.SSH = login + "@" + destination
	origin, err := git("remote", "get-url", "origin")
	if err != nil {
		return err
	}
	if !regexp.MustCompile(`^(git@[\w.-]+:|https://[\w.-]+(:\d+)?/|ssh://git@[\w.-]+(:\d+)?/)[\w./-]+$`).MatchString(origin) {
		return errors.New("use a credential-free Git origin")
	}
	const ref = "refs/remotes/origin/main"
	revision, err := git("rev-parse", "--verify", ref)
	if err != nil {
		return err
	}
	fmt.Printf("Register %s (%s) as %s\nTransfer main and its Git history from %s at %s\n", name, entry.Group, entry.SSH, origin, revision)
	if !finish {
		fmt.Printf("Initial session: %s · provision.sh %s\nChanges SSH, firewall, swap and accounts. Keep the provider console available.\n", host, strings.Join(params, " "))
		fmt.Printf("At verification, open a second terminal and keep it open through installation.\nssh -oControlPath=none -oPreferredAuthentications=publickey %s\nsudo -k\nsudo -v\n", entry.SSH)
	}
	fmt.Println("Install /usr/local/bin/infra from", entry.SSH+":~/infra-scripts")
	if enabled(c, "dry-run") {
		return nil
	}
	if err := confirm("Continue with " + entry.SSH + "?"); err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "infra-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	bundle := filepath.Join(dir, "main.bundle")
	if _, err = git("bundle", "create", bundle, ref); err != nil {
		return err
	}
	bundled, err := git("bundle", "list-heads", bundle)
	if err != nil {
		return err
	}
	published, err := git("ls-remote", "--exit-code", "origin", "refs/heads/main")
	if err != nil || !slices.Equal(strings.Fields(bundled), []string{revision, ref}) || !slices.Equal(strings.Fields(published), []string{revision, "refs/heads/main"}) {
		return errors.New("origin changed. Fetch main and review the new revision")
	}
	if !finish {
		if err := stage(host, bundle, revision, origin, "provision", params); err != nil {
			return err
		}
	}
	if err := stage(entry.SSH, bundle, revision, origin, "dashboard", []string{login}); err != nil {
		return err
	}
	return editServer(entry, false)
}

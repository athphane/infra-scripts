package tools

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var originPattern = regexp.MustCompile(`^(?:https://github\.com(?::443)?/|ssh://(?:git@)?github\.com(?::22)?/|git@github\.com(?:-iuser_[0-9]+)?:)([A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+)$`)

func repository(remote string) (string, error) {
	match := originPattern.FindStringSubmatch(remote)
	if match == nil {
		return "", errors.New("expected a GitHub HTTPS or SSH origin remote")
	}
	repo := strings.TrimSuffix(match[1], ".git")
	if !filepath.IsLocal(repo) || filepath.Clean(repo) != repo {
		return "", errors.New("invalid repository name")
	}
	return repo, nil
}

func prepareKey(dir, key string) (string, error) {
	if !regexp.MustCompile(`^/[A-Za-z0-9/_.-]+$`).MatchString(key) {
		return "", errors.New("expected an absolute key path without SSH tokens")
	}
	public := key + ".pub"
	for _, path := range []string{dir, filepath.Join(dir, "config"), key, public} {
		info, err := os.Lstat(path)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return "", err
		}
		if path == dir && !info.IsDir() || path != dir && !info.Mode().IsRegular() {
			return "", errors.New("refusing symlink or unexpected SSH file type")
		}
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", err
	}
	if err := os.Chmod(dir, 0700); err != nil {
		return "", err
	}
	_, privateErr := os.Stat(key)
	_, publicErr := os.Stat(public)
	if errors.Is(privateErr, os.ErrNotExist) && errors.Is(publicErr, os.ErrNotExist) {
		if err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key, "-C", "GitHub deployment").Run(); err != nil {
			return "", err
		}
	} else if privateErr != nil || publicErr != nil {
		return "", errors.New("both private and public key files are required")
	}
	if err := os.Chmod(key, 0600); err != nil {
		return "", err
	}
	if err := exec.Command("ssh-keygen", "-l", "-f", public).Run(); err != nil {
		return "", err
	}
	raw, err := os.ReadFile(public)
	return strings.TrimSpace(string(raw)), err
}

func configure(dir, key string) error {
	const begin = "# BEGIN infra-scripts GitHub deploy key"
	const end = "# END infra-scripts GitHub deploy key"
	path := filepath.Join(dir, "config")
	raw, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	exists := err == nil
	original := string(raw)
	remaining := original
	if strings.Contains(original, begin) || strings.Contains(original, end) {
		pattern := regexp.MustCompile("(?ms)^" + begin + "\\n.*?^" + end + "$\\n?")
		if strings.Count(original, begin) != 1 || strings.Count(original, end) != 1 || !pattern.MatchString(original) {
			return errors.New("malformed managed GitHub SSH configuration block")
		}
		remaining = pattern.ReplaceAllString(original, "")
	}
	// Restore the scope of pre-existing top-level defaults.
	updated := fmt.Sprintf(`%s
Host github.com
    HostName github.com
    User git
    IdentityFile "%s"
    IdentitiesOnly yes
    StrictHostKeyChecking ask
Host *
%s
%s`, begin, key, end, remaining)
	if updated == original {
		return os.Chmod(path, 0600)
	}
	if exists {
		if err := create(fmt.Sprintf("%s.infra-backup-%d", path, time.Now().UnixNano()), raw); err != nil {
			return err
		}
	}
	f, err := os.CreateTemp(dir, ".config-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.WriteString(updated)
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

func github(args []string) error {
	if len(args) < 2 {
		return usage
	}
	action, key := args[0], args[1]
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	dir := filepath.Join(home, ".ssh")
	var repo string
	git := func(params ...string) *exec.Cmd {
		return exec.Command("git", append([]string{"-C", args[2]}, params...)...)
	}
	switch action {
	case "checkout", "prepare":
		if len(args) != 3 {
			return usage
		}
		out, err := git("remote", "get-url", "origin").Output()
		if err != nil {
			return err
		}
		repo, err = repository(strings.TrimSpace(string(out)))
		if err != nil {
			return err
		}
		fmt.Println("Repository:", repo)
	case "configure":
		if len(args) != 2 {
			return usage
		}
	default:
		return usage
	}
	public, err := prepareKey(dir, key)
	if err != nil {
		return err
	}
	if action == "prepare" {
		fmt.Printf("GitHub deploy keys: https://github.com/%s/settings/keys\n", repo)
	} else {
		if err := configure(dir, key); err != nil {
			return err
		}
		fmt.Println("SSH config:", filepath.Join(dir, "config"))
	}
	if action == "checkout" {
		if err := git("remote", "set-url", "origin", "git@github.com:"+repo+".git").Run(); err != nil {
			return err
		}
		err := git("config", "--local", "--get-all", "core.sshCommand").Run()
		var exit *exec.ExitError
		if err == nil {
			return git("config", "--local", "--unset-all", "core.sshCommand").Run()
		}
		if !errors.As(err, &exit) || exit.ExitCode() != 1 {
			return err
		}
	}
	fmt.Println("Public key:", public)
	return nil
}

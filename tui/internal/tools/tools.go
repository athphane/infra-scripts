package tools

import (
	"crypto/rand"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/google/shlex"
)

//go:embed assets.conf
var assets string

var usage = errors.New("invalid infra helper arguments")

func Run(args []string) error {
	if len(args) == 0 {
		return usage
	}
	switch args[0] {
	case "github":
		return github(args[1:])
	case "migration":
		return migration(args[1:])
	case "secret":
		var token [24]byte
		if _, err := rand.Read(token[:]); err != nil {
			return err
		}
		fmt.Printf("%x\n", token)
		return nil
	case "nginx", "brotli":
		if len(args) != 3 {
			return usage
		}
		if args[0] == "brotli" {
			return buildModules(args[1], args[2])
		}
		return nginx(args[1], args[2])
	}
	return usage
}

func nginx(action, path string) error {
	if action == "assets" {
		return os.WriteFile(path, []byte(assets), 0644)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	text := string(raw)
	switch action {
	case "main":
		const include = "include /etc/nginx/infra-modules/*.conf;"
		if strings.Contains(text, include) {
			return nil
		}
		text = include + "\n" + text
	case "site":
		if regexp.MustCompile(`(?m)^\s*location\s+[^\n]*(build|assets|css|/js|fonts|images|woff|png|svg)`).MatchString(text) {
			return errors.New("review existing static asset locations before applying this profile")
		}
		const include = "include /etc/nginx/snippets/infra-static-assets.conf;"
		if strings.Contains(text, include) {
			return nil
		}
		roots := regexp.MustCompile(`(?m)^([ \t]*)root\s+[^;]+;`).FindAllStringSubmatchIndex(text, -1)
		if len(roots) != 1 {
			return errors.New("expected one public document root in the site config")
		}
		match := roots[0]
		text = text[:match[1]] + "\n" + text[match[2]:match[3]] + include + text[match[1]:]
	default:
		return usage
	}
	return os.WriteFile(path, []byte(text), 0644)
}

func buildModules(root, version string) error {
	raw, err := os.ReadFile(filepath.Join(root, "nginx-build.txt"))
	if err != nil {
		return err
	}
	_, line, ok := strings.Cut(string(raw), "configure arguments: ")
	if !ok {
		return errors.New("missing nginx configure arguments")
	}
	args, err := shlex.Split(strings.TrimSpace(line))
	if err != nil {
		return err
	}
	compat := false
	for _, arg := range args {
		if strings.HasPrefix(arg, "--add-module=") || strings.HasPrefix(arg, "--add-dynamic-module=") {
			return errors.New("unexpected third-party nginx module")
		}
		if arg == "--with-compat" {
			compat = true
		}
	}
	if !compat {
		args = append(args, "--with-compat")
	}
	args = append(args, "--add-dynamic-module="+filepath.Join(root, "module"))
	for _, cmd := range []*exec.Cmd{exec.Command("./configure", args...), exec.Command("make", "-j1", "modules")} {
		cmd.Dir = filepath.Join(root, "nginx-"+version)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			return err
		}
	}
	return nil
}

func create(path string, data []byte) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	return errors.Join(err, f.Close())
}

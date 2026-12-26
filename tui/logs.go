package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Never pass the administrator's environment, supplementary groups or agent
// socket into application code.
func asOwner(cmd *exec.Cmd, owner string) error {
	if !accountPattern.MatchString(owner) {
		return errors.New("invalid site owner")
	}
	account, err := user.Lookup(owner)
	if err != nil {
		return err
	}
	uid, uidErr := strconv.ParseUint(account.Uid, 10, 32)
	gid, gidErr := strconv.ParseUint(account.Gid, 10, 32)
	if uidErr != nil || gidErr != nil || uid == 0 || gid == 0 {
		return errors.New("requires an unprivileged site account")
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid), Groups: []uint32{}}}
	cmd.Env = []string{"HOME=" + account.HomeDir, "USER=" + owner, "LOGNAME=" + owner, "PATH=/usr/local/bin:/usr/bin:/bin", "LANG=C.UTF-8"}
	return nil
}

func artisan(s site, action string) string {
	if !s.Laravel {
		return "No Laravel application detected."
	}
	if !versionPattern.MatchString(s.PHP) {
		return "Unknown PHP version."
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/php"+s.PHP, "artisan", action, "--no-ansi", "--no-interaction")
	cmd.Dir = s.Path
	if err := asOwner(cmd, s.User); err != nil {
		return err.Error()
	}
	output, err := cmd.Output()
	if ctx.Err() != nil {
		return "Artisan " + action + " timed out."
	}
	if err != nil {
		return "Artisan " + action + " failed. Check the application logs."
	}
	if len(output) == 0 {
		return "Artisan returned no information."
	}
	return cleanText(string(output))
}

func logTail(pattern string) string {
	var newest string
	var latest time.Time
	for _, path := range files(pattern) {
		info, err := os.Lstat(path)
		if err == nil && info.ModTime().After(latest) {
			latest = info.ModTime()
			newest = path
		}
	}
	if newest == "" {
		return "No matching logs found."
	}
	f, err := os.OpenFile(newest, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "Log unavailable."
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return "Expected a regular log file."
	}
	const limit = 131072
	data, err := io.ReadAll(io.NewSectionReader(f, max(0, info.Size()-limit), limit))
	if err != nil {
		return "Log unavailable."
	}
	lines := strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
	return newest + "\n\n" + strings.Join(lines[max(0, len(lines)-200):], "\n")
}

func applicationLog(s site, kind string) string {
	pattern := "logs/php-error.log"
	if kind == "Laravel log" {
		pattern = "storage/logs/laravel*.log"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// Re-exec before globbing so even directory traversal runs as the site owner.
	cmd := exec.CommandContext(ctx, "/proc/self/exe", "_log", filepath.Join(s.Path, pattern))
	cmd.Dir = "/"
	if err := asOwner(cmd, s.User); err != nil {
		return err.Error()
	}
	data, err := cmd.Output()
	if err != nil {
		return "Log unavailable."
	}
	return string(data)
}

func workerLog(g worker) error {
	dir := filepath.Join("/var/log/supervisor", g.Program)
	var choices []string
	found := map[string]string{}
	suffix := regexp.MustCompile(`^[0-9]{2,}$`)
	for _, path := range files(filepath.Join(dir, g.Program+"-*.log")) {
		number := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(path), g.Program+"-"), ".log")
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() || !suffix.MatchString(number) {
			continue
		}
		name := g.Program + "_" + number
		for _, process := range g.Processes {
			if strings.HasPrefix(process, name+" ") {
				name = process
				break
			}
		}
		choices = append(choices, name)
		found[name] = path
	}
	if len(choices) == 0 {
		return page("No worker logs available.")
	}
	choice, err := choose(fmt.Sprintf("Worker group %s", g.Name), choices)
	if err != nil {
		return err
	}
	return page(logTail(found[choice]))
}

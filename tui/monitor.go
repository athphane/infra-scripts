package main

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
)

func stateDir() string {
	if path := os.Getenv("INFRA_STATE_DIR"); path != "" {
		return path
	}
	return "/var/lib/infra-scripts"
}

func backupStatus(dir, name string, now time.Time) string {
	const unreadable = "backup record unreadable"
	var run struct {
		Options  []string
		Result   string
		Finished string `json:"finished_at"`
	}
	data, err := os.ReadFile(filepath.Join(dir, "runs", name+".json"))
	if err == nil {
		if json.Unmarshal(data, &run) != nil || strings.TrimSpace(string(data)) == "null" {
			return unreadable
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return unreadable
	}
	backup := slices.Contains(run.Options, "action=backup")
	marker, err := os.ReadFile(filepath.Join(dir, name+".last"))
	stamp := strings.TrimSpace(string(marker))
	if errors.Is(err, os.ErrNotExist) {
		if backup && run.Result == "succeeded" {
			stamp = run.Finished
		}
	} else if err != nil {
		return unreadable
	}
	status := "last backup unknown"
	if stamp != "" {
		when, err := time.Parse(time.RFC3339, stamp)
		if err != nil {
			return unreadable
		}
		if hours := now.Sub(when).Hours(); hours >= 0 {
			status = fmt.Sprintf("%s (%.1fh ago)", stamp, hours)
			if hours >= 24 {
				status += " · over 24h"
			}
		}
	}
	if backup && run.Result == "failed" {
		status += " · latest backup failed"
	}
	return status
}

func backups(dir string) string {
	names := map[string]bool{}
	for _, pattern := range []string{"mysql-backup-*.last", "runs/mysql-backup-*.json"} {
		for _, path := range files(filepath.Join(dir, pattern)) {
			names[strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))] = true
		}
	}
	if len(names) == 0 {
		return "No MySQL backup records."
	}
	var rows []string
	for _, name := range slices.Sorted(maps.Keys(names)) {
		rows = append(rows, strings.TrimPrefix(name, "mysql-backup-")+"   "+backupStatus(dir, name, time.Now()))
	}
	return strings.Join(rows, "\n")
}

type hashes map[string]string

func snapshot(root string) (hashes, error) {
	current := hashes{}
	patterns := []string{"etc/nginx/sites-enabled/*", "etc/php/*/fpm/pool.d/infra-*.conf", "etc/supervisor/conf.d/infra-laravel-*.conf", "var/spool/cron/crontabs/*"}
	for _, pattern := range patterns {
		for _, path := range files(filepath.Join(root, pattern)) {
			name := filepath.Base(path)
			if strings.HasPrefix(name, ".") {
				continue
			}
			key, err := filepath.Rel(root, path)
			if err != nil {
				return nil, err
			}
			info, err := os.Lstat(path)
			if err != nil {
				return nil, err
			}
			if info.Mode()&os.ModeSymlink != 0 {
				dest, err := os.Readlink(path)
				if err != nil {
					return nil, err
				}
				resolved := dest
				if !filepath.IsAbs(dest) {
					resolved = filepath.Join(filepath.Dir(path), dest)
				}
				target := filepath.Join(root, "etc/nginx/sites-available", name)
				targetInfo, err := os.Lstat(target)
				if pattern != patterns[0] || filepath.Clean(resolved) != target || err == nil && targetInfo.Mode()&os.ModeSymlink != 0 {
					current[key] = fmt.Sprintf("link:%x", sha256.Sum256([]byte(dest)))
					continue
				}
				if err != nil {
					return nil, err
				}
				path, info = target, targetInfo
			}
			if !info.Mode().IsRegular() {
				return nil, fmt.Errorf("cannot inspect %s", path)
			}
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			if strings.Contains(key, "cron/crontabs/") && !strings.Contains(string(data), "infra-scripts laravel-scheduler") {
				continue
			}
			current[key] = fmt.Sprintf("%x", sha256.Sum256(data))
		}
	}
	return current, nil
}

const baseline = "monitor-baseline.json"

func compare(dir string, current hashes) (string, error) {
	raw, err := os.ReadFile(filepath.Join(dir, baseline))
	if errors.Is(err, os.ErrNotExist) {
		return "No baseline saved.", nil
	}
	if err != nil {
		return "", err
	}
	var previous hashes
	if json.Unmarshal(raw, &previous) != nil || previous == nil {
		return "", errors.New("invalid baseline")
	}
	all := maps.Clone(previous)
	maps.Copy(all, current)
	var rows []string
	for _, key := range slices.Sorted(maps.Keys(all)) {
		old, was := previous[key]
		value, is := current[key]
		switch {
		case !was:
			rows = append(rows, "Added    "+key)
		case !is:
			rows = append(rows, "Removed  "+key)
		case old != value:
			rows = append(rows, "Changed  "+key)
		}
	}
	if len(rows) == 0 {
		return "No configuration changes.", nil
	}
	return strings.Join(rows, "\n"), nil
}

func saveBaseline(dir string, current hashes) error {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() || int(info.Sys().(*syscall.Stat_t).Uid) != os.Geteuid() || info.Mode().Perm()&0022 != 0 {
		return errors.New("unsafe monitoring state directory")
	}
	return writeJSON(filepath.Join(dir, baseline), current)
}

func monitoring(sites []site) string {
	rows := []string{"SCHEDULER EXITS"}
	for _, s := range sites {
		if s.Laravel {
			rows = append(rows, s.Domain+"   "+strings.SplitN(history(s), "\n", 2)[0])
		}
	}
	if len(rows) == 1 {
		rows = append(rows, "No Laravel sites detected.")
	}
	current, err := snapshot("/")
	var drift string
	if err == nil {
		drift, err = compare(stateDir(), current)
	}
	if err != nil {
		drift = "Comparison unavailable. " + err.Error()
	}
	return strings.Join(append(rows, "", "MYSQL BACKUPS", backups(stateDir()), "", "CONFIGURATION", drift), "\n")
}

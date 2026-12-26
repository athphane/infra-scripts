package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type object map[string]any

func nullable(value string) any {
	if value == "" {
		return nil
	}
	return value
}

func gitState(checkout, before, target string, locked bool) object {
	state := object{"before_sha": nullable(before), "target_sha": nullable(target), "checkout_sha": nil, "incoming_commits": nil, "commit": nil}
	if !locked {
		return state
	}
	read := func(args ...string) string {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, "git", append([]string{"-C", checkout}, args...)...).Output()
		if err != nil {
			return ""
		}
		return strings.TrimRight(string(out), "\n")
	}
	head := read("rev-parse", "--verify", "HEAD")
	state["checkout_sha"] = nullable(head)
	if before != "" && target != "" {
		count, err := strconv.Atoi(read("rev-list", "--count", before+".."+target))
		if err == nil {
			state["incoming_commits"] = count
		}
	}
	if target == "" {
		target = head
	}
	if target != "" {
		fields := strings.SplitN(read("show", "-s", "--no-show-signature", "--format=%an%x00%aI%x00%cI%x00%s", target), "\x00", 4)
		if len(fields) == 4 {
			state["commit"] = object{"sha": target, "author": fields[0], "authored_at": fields[1], "committed_at": fields[2], "subject": fields[3]}
		}
	}
	return state
}

func githubContext() any {
	ci := map[string]string{}
	for _, key := range strings.Fields("repository workflow run_id run_number run_attempt actor event_name sha ref server_url") {
		if value := os.Getenv("GITHUB_" + strings.ToUpper(key)); value != "" {
			ci[key] = value
		}
	}
	if ci["server_url"] != "" && ci["repository"] != "" && ci["run_id"] != "" {
		ci["run_url"] = ci["server_url"] + "/" + ci["repository"] + "/actions/runs/" + ci["run_id"]
	}
	if len(ci) == 0 {
		return nil
	}
	return ci
}

func deployReport(args []string) error {
	// Never surface parser or transport errors containing configuration values.
	failure := errors.New("deployment webhook unavailable")
	if len(args) < 14 {
		return failure
	}
	var config struct {
		URL, Secret, App string
		Environment      any
		Context          object
	}
	config.Context = object{}
	raw, err := os.ReadFile(args[0])
	if err != nil || json.Unmarshal(raw, &config) != nil || config.Secret == "" || config.Context == nil {
		return failure
	}
	endpoint, err := url.Parse(config.URL)
	if err != nil || endpoint.Scheme != "https" || endpoint.Hostname() == "" || endpoint.User != nil {
		return failure
	}
	if extra := os.Getenv("DEPLOY_REPORT_CONTEXT_JSON"); extra != "" {
		if json.Unmarshal([]byte(extra), &config.Context) != nil || config.Context == nil {
			return failure
		}
	}
	id, status, exit, checkout := args[1], args[2], args[3], args[4]
	if config.App == "" {
		config.App = filepath.Base(checkout)
	}
	stamp := func(seconds int64) string { return time.Unix(seconds, 0).UTC().Format("2006-01-02T15:04:05-07:00") }
	now := time.Now().Unix()
	var started int64
	var timeline []object
	for _, step := range args[13:] {
		name, value, _ := strings.Cut(step, ":")
		epoch, err := strconv.ParseInt(value, 10, 64)
		if err != nil {
			return failure
		}
		if len(timeline) == 0 {
			started = epoch
		}
		timeline = append(timeline, object{"stage": name, "started_at": stamp(epoch)})
	}
	host, _ := os.Hostname()
	data := object{
		"app": config.App, "environment": config.Environment, "host": host, "checkout": checkout,
		"branch": args[5], "php_version": args[6], "status": status, "error": nullable(args[9]),
		"options":    object{"migrate": args[7] == "true", "worker_restart": nullable(strings.TrimLeft(args[8], "-"))},
		"started_at": stamp(started), "finished_at": nil, "exit_code": nil, "duration_seconds": nil,
		"stage": timeline[len(timeline)-1]["stage"], "timeline": timeline,
		"git": gitState(checkout, args[10], args[11], args[12] == "true"), "github": githubContext(),
	}
	if exit != "" {
		code, err := strconv.Atoi(exit)
		if err != nil {
			return failure
		}
		data["exit_code"] = code
		data["finished_at"] = stamp(now)
		data["duration_seconds"] = max(0, now-started)
	}
	body, err := json.Marshal(object{
		"schema_version": 1, "id": id + "." + status, "correlation_id": id, "source": "infra-scripts/deploy-laravel",
		"type": "deployment." + status, "subject": config.App, "time": stamp(now), "context": config.Context, "data": data,
	})
	if err != nil {
		return failure
	}
	mac := hmac.New(sha256.New, []byte(config.Secret))
	mac.Write(body)
	req, err := http.NewRequest(http.MethodPost, config.URL, bytes.NewReader(body))
	if err != nil {
		return failure
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "infra-scripts-deploy-reporter/1.0")
	req.Header.Set("X-Hub-Signature-256", fmt.Sprintf("sha256=%x", mac.Sum(nil)))
	client := http.Client{Timeout: 3 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	response, err := client.Do(req)
	if err != nil {
		return failure
	}
	defer response.Body.Close()
	if response.StatusCode/100 != 2 {
		return fmt.Errorf("deployment webhook returned HTTP %d", response.StatusCode)
	}
	return nil
}

package main

import (
	"context"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func fileText(path string) string {
	data, _ := os.ReadFile(path)
	return string(data)
}

func regular(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

func files(pattern string) []string {
	paths, _ := filepath.Glob(pattern)
	return paths
}

func output(ctx context.Context, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = []string{"LC_ALL=C", "PATH=/usr/sbin:/usr/bin:/sbin:/bin"}
	raw, err := cmd.Output()
	return strings.TrimSpace(string(raw)), err
}

func sampleCPU() (float64, float64, error) {
	fields := strings.Fields(strings.SplitN(fileText("/proc/stat"), "\n", 2)[0])
	if len(fields) < 9 {
		return 0, 0, errors.New("CPU counters unavailable")
	}
	var total, idle float64
	for i, value := range fields[1:9] {
		n, err := strconv.ParseFloat(value, 64)
		if err != nil {
			return 0, 0, err
		}
		total += n
		if i == 3 || i == 4 {
			idle += n
		}
	}
	return total, idle, nil
}

func systemResources() (resources, error) {
	var r resources
	start, idle, err := sampleCPU()
	if err != nil {
		return r, err
	}
	time.Sleep(150 * time.Millisecond)
	end, rest, err := sampleCPU()
	if err != nil {
		return r, err
	}
	r.CPU = 100 * (1 - (rest-idle)/max(1, end-start))
	var available float64
	for _, line := range strings.Split(fileText("/proc/meminfo"), "\n") {
		var key string
		var n float64
		fmt.Sscan(line, &key, &n)
		switch key {
		case "MemTotal:":
			r.MemoryTotal = n * 1024
		case "MemAvailable:":
			available = n * 1024
		}
	}
	if r.MemoryTotal == 0 {
		return r, errors.New("memory counters unavailable")
	}
	r.Memory = r.MemoryTotal - available
	var disk syscall.Statfs_t
	if err := syscall.Statfs("/", &disk); err != nil {
		return r, err
	}
	r.DiskTotal = float64(disk.Blocks) * float64(disk.Bsize)
	r.Disk = float64(disk.Blocks-disk.Bfree) * float64(disk.Bsize)
	var uptime float64
	fmt.Sscan(fileText("/proc/uptime"), &uptime)
	r.Uptime = int(uptime)
	fmt.Sscan(fileText("/proc/loadavg"), &r.Load[0], &r.Load[1], &r.Load[2])
	return r, nil
}

func services(ctx context.Context) map[string]string {
	raw, err := output(ctx, "systemctl", "list-units", "--all", "--plain", "--no-legend", "--no-pager",
		"nginx.service", "php*-fpm.service", "mysql.service", "mariadb.service", "postgresql@*.service",
		"redis-server.service", "valkey*.service", "supervisor.service", "cron.service", "docker.service")
	if err != nil {
		return nil
	}
	units := map[string]string{}
	for _, line := range strings.Split(raw, "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 4 && fields[1] != "not-found" {
			units[strings.TrimSuffix(fields[0], ".service")] = fields[2]
		}
	}
	return units
}

func certificate(root, path, exposure string) string {
	if path == "" {
		if exposure == "tunnel" {
			return "external"
		}
		return "none"
	}
	path = filepath.Join(root, filepath.Clean(path))
	if !regular(path) {
		return "unknown"
	}
	block, _ := pem.Decode([]byte(fileText(path)))
	if block == nil {
		return "unknown"
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return "unknown"
	}
	date := cert.NotAfter.UTC().Format(time.DateOnly)
	remaining := time.Until(cert.NotAfter)
	if remaining < 0 {
		return "expired " + date
	}
	return fmt.Sprintf("expires %s (%d days)", date, int(remaining.Hours()/24))
}

func poolVersion(root, owner string) string {
	var versions []string
	for _, path := range files(filepath.Join(root, "etc/php/*/fpm/pool.d/infra-"+owner+".conf")) {
		version := filepath.Base(filepath.Dir(filepath.Dir(filepath.Dir(path))))
		if !versionPattern.MatchString(version) || !regular(path) {
			continue
		}
		for _, line := range strings.Split(fileText(path), "\n") {
			key, v, ok := strings.Cut(line, "=")
			if ok && strings.TrimSpace(key) == "listen" && strings.TrimSpace(v) == "/run/php/infra-"+owner+".sock" {
				versions = append(versions, version)
				break
			}
		}
	}
	if len(versions) != 1 {
		return ""
	}
	return versions[0]
}

var (
	commentPattern = regexp.MustCompile(`#.*`)
	proxyPattern   = regexp.MustCompile(`^http://127\.0\.0\.1:[0-9]{1,5}$`)
	socketPattern  = regexp.MustCompile(`^unix:/run/php/infra-([a-z][a-z0-9_]{0,30})\.sock$`)
)

func parseSite(root, domain, config string) *site {
	if !validDomain(domain) {
		return nil
	}
	directives := map[string][]string{}
	config = commentPattern.ReplaceAllString(config, "")
	for _, part := range strings.FieldsFunc(config, func(r rune) bool { return r == ';' || r == '{' || r == '}' }) {
		f := strings.Fields(part)
		if len(f) > 1 {
			directives[f[0]] = append(directives[f[0]], strings.Join(f[1:], " "))
		}
	}
	names := strings.Fields(strings.Join(directives["server_name"], " "))
	if !slices.Contains(names, domain) {
		return nil
	}
	s := &site{Domain: domain, Aliases: []string{}, Workers: []worker{}, Scheduler: "—", Exposure: "direct"}
	for _, alias := range names {
		if alias != domain && validDomain(alias) && !slices.Contains(s.Aliases, alias) {
			s.Aliases = append(s.Aliases, alias)
		}
	}
	base := "/srv/www/" + domain
	app := filepath.Join(root, base)
	if proxies := directives["proxy_pass"]; len(proxies) > 0 {
		if !proxyPattern.MatchString(proxies[0]) {
			return nil
		}
		s.Type = "proxy"
		s.Upstream = proxies[0]
	} else if slices.Contains(directives["root"], base+"/public") {
		s.Path = base
		if sockets := directives["fastcgi_pass"]; len(sockets) > 0 {
			match := socketPattern.FindStringSubmatch(sockets[0])
			if match == nil {
				return nil
			}
			s.Type = "php"
			s.User = match[1]
			s.PHP = poolVersion(root, s.User)
			s.Laravel = regular(app+"/artisan") && regular(app+"/composer.json")
		} else {
			s.Type = "static"
			if info, err := os.Stat(app); err == nil {
				uid := fmt.Sprint(info.Sys().(*syscall.Stat_t).Uid)
				if account, err := user.LookupId(uid); err == nil {
					s.User = account.Username
				}
			}
		}
	} else {
		return nil
	}
	if slices.Contains(directives["listen"], "127.0.0.1:8080") {
		s.Exposure = "tunnel"
	}
	path := ""
	if certs := directives["ssl_certificate"]; len(certs) > 0 {
		path = certs[0]
		if !filepath.IsAbs(path) {
			s.Certificate = "unknown"
		}
	}
	if s.Certificate == "" {
		s.Certificate = certificate(root, path, s.Exposure)
	}
	return s
}

func discover(root string) []site {
	sites := []site{}
	for _, path := range files(filepath.Join(root, "etc/nginx/sites-enabled/*")) {
		if !regular(path) {
			continue
		}
		if s := parseSite(root, filepath.Base(path), fileText(path)); s != nil {
			sites = append(sites, *s)
		}
	}
	return sites
}

func attachBackends(root string, sites []site) {
	listeners := map[string]bool{}
	unavailable := map[string]bool{}
	for kind, file := range map[string]string{"php": "unix", "proxy": "tcp"} {
		raw, err := os.ReadFile(filepath.Join(root, "proc/net", file))
		unavailable[kind] = err != nil
		for _, line := range strings.Split(string(raw), "\n") {
			f := strings.Fields(line)
			if kind == "php" && len(f) >= 8 && f[3] == "00010000" {
				listeners[f[7]] = true
			}
			if kind == "proxy" && len(f) >= 4 && f[3] == "0A" {
				addr, port, _ := strings.Cut(f[1], ":")
				if addr == "0100007F" || addr == "00000000" {
					n, err := strconv.ParseUint(port, 16, 16)
					if err == nil {
						listeners[fmt.Sprint(n)] = true
					}
				}
			}
		}
	}
	for i := range sites {
		s := &sites[i]
		target := "/run/php/infra-" + s.User + ".sock"
		if s.Type == "proxy" {
			target = strings.TrimPrefix(s.Upstream, "http://127.0.0.1:")
		}
		switch {
		case s.Type == "static":
			s.Backend = "—"
		case unavailable[s.Type]:
			s.Backend = "unknown"
		case listeners[target]:
			s.Backend = "listening"
		default:
			s.Backend = "unseen"
		}
	}
}

func localInventory(ctx context.Context) (*inventory, error) {
	if os.Geteuid() != 0 {
		return nil, errors.New("run with sudo to inspect server configuration")
	}
	r, err := systemResources()
	if err != nil {
		return nil, err
	}
	data := &inventory{Resources: r, Services: services(ctx), Sites: discover("/")}
	attachBackends("/", data.Sites)
	attachWorkers(ctx, "/", data.Sites)
	attachSchedules(ctx, data.Sites)
	return data, ctx.Err()
}

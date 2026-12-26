package tools

import (
	"archive/tar"
	"compress/gzip"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

var assignment = regexp.MustCompile(`^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$`)
var payloads = []string{"source.env", "files.tar.gz", "database.sql.gz"}

type manifest struct {
	Format       int               `json:"format"`
	Database     string            `json:"database"`
	Domain       string            `json:"domain"`
	PHP          string            `json:"php"`
	MySQL        string            `json:"mysql"`
	Architecture string            `json:"architecture"`
	Checksums    map[string]string `json:"sha256"`
}

func settings(path string) ([]string, map[string]string, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, nil, err
	}
	lines := strings.Split(strings.TrimSuffix(strings.ReplaceAll(string(raw), "\r\n", "\n"), "\n"), "\n")
	values := map[string]string{}
	for _, line := range lines {
		m := assignment.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		key, value := m[1], strings.TrimSpace(m[2])
		if _, ok := values[key]; ok {
			return nil, nil, fmt.Errorf("duplicate environment key: %s", key)
		}
		if len(value) > 0 && (value[0] == '"' || value[0] == 39) {
			if !regexp.MustCompile(value[:1] + `\s*(?:#.*)?$`).MatchString(value[1:]) {
				return nil, nil, fmt.Errorf("multiline value for %s needs review", key)
			}
		}
		values[key] = value
	}
	return lines, values, nil
}

func source(path string) (manifest, []string, error) {
	var m manifest
	lines, values, err := settings(path)
	if err != nil {
		return m, nil, err
	}
	for key, def := range map[string]string{"DB_PORT": "3306", "APP_MAINTENANCE_DRIVER": "file"} {
		if _, ok := values[key]; !ok {
			values[key] = def
		}
	}
	for _, key := range strings.Fields(`
DB_CONNECTION DB_DATABASE DB_HOST DB_PORT DB_URL DATABASE_URL APP_KEY
APP_MAINTENANCE_DRIVER APP_URL
`) {
		v := values[key]
		if len(v) > 0 && (v[0] == '"' || v[0] == 39) {
			v = v[1:strings.LastIndexByte(v, v[0])]
		} else {
			v = regexp.MustCompile(`\s+#`).Split(v, 2)[0]
		}
		if strings.ContainsAny(v, "$\\") {
			return m, nil, fmt.Errorf("expected a literal %s", key)
		}
		values[key] = v
	}
	db := values["DB_DATABASE"]
	if !regexp.MustCompile(`^[a-z][a-z0-9_]{0,26}$`).MatchString(db) ||
		slices.Contains(strings.Fields("mysql sys information_schema performance_schema"), db) {
		return m, nil, errors.New("invalid or reserved database name")
	}
	if values["DB_CONNECTION"] != "mysql" ||
		values["DB_PORT"] != "3306" ||
		!slices.Contains([]string{"localhost", "127.0.0.1"}, values["DB_HOST"]) ||
		values["DB_URL"] != "" ||
		values["DATABASE_URL"] != "" {
		return m, nil, errors.New("expected local MySQL on port 3306 without connection URLs")
	}
	if values["APP_KEY"] == "" || values["APP_MAINTENANCE_DRIVER"] != "file" {
		return m, nil, errors.New("original APP_KEY and file maintenance mode required")
	}
	u, err := url.Parse(values["APP_URL"])
	if err != nil ||
		u.User != nil ||
		u.Host != u.Hostname() ||
		(u.Scheme != "http" && u.Scheme != "https") ||
		u.RawQuery != "" ||
		u.Fragment != "" ||
		(u.Path != "" && u.Path != "/") {
		return m, nil, errors.New("expected a plain HTTP(S) APP_URL")
	}
	host := strings.ToLower(u.Host)
	if len(host) > 253 ||
		!strings.Contains(host, ".") ||
		strings.Contains(host, "..") ||
		!regexp.MustCompile(`^[a-z0-9][a-z0-9.-]*[a-z0-9]$`).MatchString(host) {
		return m, nil, errors.New("unsupported hostname")
	}
	return manifest{Database: db, Domain: host, Format: 1}, lines, nil
}

func environment(src, credentials, dst string) error {
	_, lines, err := source(src)
	if err != nil {
		return err
	}
	_, values, err := settings(credentials)
	if err != nil {
		return err
	}
	keys := strings.Fields("DB_CONNECTION DB_HOST DB_PORT DB_DATABASE DB_USERNAME DB_PASSWORD")
	if len(values) != len(keys) {
		return errors.New("unexpected destination credentials")
	}
	var out []string
	for _, line := range lines {
		m := assignment.FindStringSubmatch(line)
		if m == nil || (!strings.HasPrefix(m[1], "DB_") && m[1] != "DATABASE_URL") {
			out = append(out, line)
		}
	}
	for _, key := range keys {
		value, ok := values[key]
		if !ok {
			return fmt.Errorf("missing %s", key)
		}
		out = append(out, key+"="+value)
	}
	return create(dst, []byte(strings.Join(out, "\n")+"\n"))
}

func archive(reader io.Reader) error {
	tr := tar.NewReader(reader)
	entries := map[string]byte{}
	links := map[string]string{}
	reserved := strings.Fields(".env tmp logs bootstrap/cache storage/framework storage/logs public/hot")
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		name := filepath.Clean(h.Name)
		if h.Mode&06000 != 0 {
			return errors.New("privileged file permissions")
		}
		if name == "." && h.Typeflag == tar.TypeDir {
			continue
		}
		if name == "." || !filepath.IsLocal(h.Name) || slices.Contains(strings.Split(h.Name, "/"), "..") {
			return errors.New("unsafe archive path")
		}
		if _, ok := entries[name]; ok {
			return errors.New("duplicate archive path")
		}
		for _, part := range reserved {
			if name == part || strings.HasPrefix(name, part+"/") {
				return fmt.Errorf("reserved runtime path: %s", part)
			}
		}
		if (name == "bootstrap" || name == "storage") && h.Typeflag != tar.TypeDir {
			return errors.New("invalid runtime directory")
		}
		switch h.Typeflag {
		case tar.TypeDir, tar.TypeReg:
		case tar.TypeSymlink:
			if h.Linkname == "" || filepath.IsAbs(h.Linkname) {
				return errors.New("invalid archive link")
			}
			links[name] = h.Linkname
		default:
			return errors.New("unsupported archive entry")
		}
		entries[name] = h.Typeflag
	}
	for _, name := range strings.Fields("artisan composer.json vendor/autoload.php public/index.php") {
		if entries[name] != tar.TypeReg {
			return fmt.Errorf("missing application file: %s", name)
		}
	}
	for name := range entries {
		for parent := filepath.Dir(name); parent != "."; parent = filepath.Dir(parent) {
			if _, ok := links[parent]; ok {
				return errors.New("archive entry beneath a symlink")
			}
		}
	}
	// Resolve each symlink before processing subsequent parent components.
	for name, target := range links {
		current := filepath.Dir(name)
		pending := strings.Split(target, "/")
		hops := 0
		for len(pending) > 0 {
			part := pending[0]
			pending = pending[1:]
			if part == "" || part == "." {
				continue
			}
			if part == ".." && current == "." {
				return errors.New("archive symlink escapes application")
			}
			next := filepath.Join(current, part)
			if dest, ok := links[next]; ok {
				hops++
				if hops > 40 {
					return errors.New("cyclic archive symlink")
				}
				pending = append(strings.Split(dest, "/"), pending...)
			} else {
				current = next
			}
		}
	}
	return nil
}

func checksum(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	hash := sha256.New()
	_, err = io.Copy(hash, f)
	return fmt.Sprintf("%x", hash.Sum(nil)), err
}

func compressed(path string, app bool) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	stream, err := gzip.NewReader(f)
	if err != nil {
		return err
	}
	defer stream.Close()
	if app {
		if err = archive(stream); err != nil {
			return err
		}
	}
	size, err := io.Copy(io.Discard, stream)
	if err == nil && !app && size == 0 {
		return errors.New("empty database backup")
	}
	return err
}

func verify(dir string) error {
	for _, name := range append(slices.Clone(payloads), "manifest.json") {
		info, err := os.Lstat(filepath.Join(dir, name))
		if err != nil || !info.Mode().IsRegular() {
			return fmt.Errorf("expected regular bundle file: %s", name)
		}
	}
	raw, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		return err
	}
	var m manifest
	if json.Unmarshal(raw, &m) != nil || m.Format != 1 || len(m.Checksums) != len(payloads) {
		return errors.New("invalid migration manifest")
	}
	for _, name := range payloads {
		sum, err := checksum(filepath.Join(dir, name))
		if err != nil || sum != m.Checksums[name] {
			return fmt.Errorf("bundle checksum mismatch: %s", name)
		}
	}
	meta, _, err := source(filepath.Join(dir, "source.env"))
	if err != nil {
		return err
	}
	if meta.Database != m.Database || meta.Domain != m.Domain {
		return errors.New("manifest and environment metadata differ")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+$`).MatchString(m.PHP) ||
		!regexp.MustCompile(`^8\.(0|4)\.[0-9]+([-+][A-Za-z0-9.+~-]+)?$`).MatchString(m.MySQL) ||
		strings.Contains(m.MySQL, "MariaDB") ||
		strings.Contains(m.MySQL, "Percona") {
		return errors.New("unsupported PHP or MySQL version")
	}
	if m.Architecture != "x86_64" && m.Architecture != "aarch64" {
		return errors.New("unsupported architecture")
	}
	if err = compressed(filepath.Join(dir, "files.tar.gz"), true); err != nil {
		return err
	}
	if err = compressed(filepath.Join(dir, "database.sql.gz"), false); err != nil {
		return err
	}
	fmt.Println(m.Database, m.PHP, m.Domain, m.MySQL, m.Architecture)
	return nil
}

func migration(args []string) error {
	if len(args) < 2 {
		return usage
	}
	path := args[1]
	switch args[0] {
	case "source":
		m, _, err := source(path)
		if err != nil {
			return err
		}
		fmt.Println(m.Database)
		return nil
	case "storage-link":
		public, err := os.Lstat(filepath.Join(path, "public"))
		if err != nil || !public.IsDir() {
			return errors.New("expected a real public directory in the staged application")
		}

		link := filepath.Join(path, "public/storage")
		info, err := os.Lstat(link)
		if err == nil {
			if info.Mode()&os.ModeSymlink == 0 {
				return nil
			}
			if err = os.Remove(link); err != nil {
				return err
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return os.Symlink("../storage/app/public", link)
	case "seal":
		if len(args) != 5 {
			return usage
		}
		m, _, err := source(filepath.Join(path, "source.env"))
		if err != nil {
			return err
		}
		m.PHP, m.MySQL, m.Architecture = args[2], args[3], args[4]
		m.Checksums = map[string]string{}
		for _, name := range payloads {
			m.Checksums[name], err = checksum(filepath.Join(path, name))
			if err != nil {
				return err
			}
		}
		raw, err := json.MarshalIndent(m, "", "  ")
		if err != nil {
			return err
		}
		return create(filepath.Join(path, "manifest.json"), append(raw, '\n'))
	case "verify":
		return verify(path)
	case "environment":
		if len(args) != 4 {
			return usage
		}
		return environment(path, args[2], args[3])
	case "maintenance":
		return create(path, fmt.Appendf(nil, `{"time":%d,"status":503,"retry":60,"secret":null,"redirect":null}`, time.Now().Unix()))
	}
	return usage
}

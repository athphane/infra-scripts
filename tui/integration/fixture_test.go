package integration

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

var binary string

func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "infra-tests-")
	if err != nil {
		panic(err)
	}
	binary = filepath.Join(dir, "infra-tui")
	build := exec.Command("go", "build", "-o", binary, "..")
	build.Stderr = os.Stderr
	if err := build.Run(); err != nil {
		os.RemoveAll(dir)
		panic(err)
	}
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

type fixture struct {
	*testing.T
	root  string
	input string
}

func setup(t *testing.T) *fixture {
	f := &fixture{T: t, root: t.TempDir()}
	f.must(os.CopyFS(f.path("scripts"), os.DirFS("../../scripts")))
	f.dirs("bin tui home")
	f.link(binary, "tui/infra-tui")
	f.write("scripts/common.sh", f.read("scripts/common.sh")+"\nrequire_root() { :; }\n")
	t.Setenv("TEST_ROOT", f.root)
	t.Setenv("FIXTURE_WORK", f.root)
	t.Setenv("FIXTURE_BIN", f.path("bin"))
	t.Setenv("INFRA_STATE_DIR", f.path("state"))
	t.Setenv("HOME", f.path("home"))
	t.Setenv("PATH", f.path("bin")+":/usr/bin:/bin")
	return f
}

func (f *fixture) must(err error) {
	f.Helper()
	if err != nil {
		f.Fatal(err)
	}
}

func (f *fixture) path(name string) string { return filepath.Join(f.root, name) }
func (f *fixture) dirs(names string) {
	for _, name := range strings.Fields(names) {
		f.must(os.MkdirAll(f.path(name), 0755))
	}
}

func (f *fixture) write(name, data string) {
	f.Helper()
	f.must(os.MkdirAll(filepath.Dir(f.path(name)), 0755))
	f.must(os.WriteFile(f.path(name), []byte(data), 0600))
}

func (f *fixture) read(name string) string {
	f.Helper()
	data, err := os.ReadFile(f.path(name))
	f.must(err)
	return string(data)
}

func (f *fixture) link(target, name string) { f.must(os.Symlink(target, f.path(name))) }
func (f *fixture) remove(name string)       { f.must(os.Remove(f.path(name))) }
func (f *fixture) absent(name string) {
	f.Helper()
	if _, err := os.Lstat(f.path(name)); !os.IsNotExist(err) {
		f.Fatalf("unexpected file %s", name)
	}
}

func (f *fixture) mode(name string, mode os.FileMode) {
	info, err := os.Stat(f.path(name))
	f.must(err)
	if info.Mode().Perm() != mode {
		f.Fatalf("%s: %v", name, info.Mode())
	}
}

func (f *fixture) mock(name, body string) {
	path := "bin/" + name
	f.write(path, "#!/bin/bash\nset -eu\n"+body+"\n")
	f.must(os.Chmod(f.path(path), 0755))
}

func (f *fixture) edit(name string, pairs ...string) {
	path := "scripts/" + name + ".sh"
	f.write(path, strings.NewReplacer(pairs...).Replace(f.read(path)))
}

func (f *fixture) redirect(name, prefixes string) {
	var pairs []string
	for _, prefix := range strings.Fields(prefixes) {
		pairs = append(pairs, prefix, f.root+prefix)
	}
	f.edit(name, pairs...)
}

func (f *fixture) command(want int, name string, args ...string) string {
	f.Helper()
	cmd := exec.Command(name, args...)
	cmd.Dir = f.root
	cmd.Stdin = strings.NewReader(f.input)
	raw, err := cmd.CombinedOutput()
	if cmd.ProcessState == nil || (want < 0 && err == nil) || (want >= 0 && cmd.ProcessState.ExitCode() != want) {
		f.Fatalf("%s %v: expected %d, got %v\n%s", name, args, want, err, raw)
	}
	return string(raw)
}

func (f *fixture) run(want int, name string, args ...string) string {
	f.Helper()
	return f.command(want, "bash", append([]string{f.path("scripts/" + name + ".sh")}, args...)...)
}

func (f *fixture) contains(value string, expected ...string) {
	f.Helper()
	for _, part := range expected {
		if !strings.Contains(value, part) {
			f.Fatalf("missing %q in %s", part, value)
		}
	}
}

func (f *fixture) reject(value string, parts ...string) {
	f.Helper()
	for _, part := range parts {
		if strings.Contains(value, part) {
			f.Fatalf("unexpected %q", part)
		}
	}
}

func (f *fixture) equal(actual, expected string) {
	f.Helper()
	if actual != expected {
		f.Fatalf("got %q, expected %q", actual, expected)
	}
}

func (f *fixture) inject(name, helper, marker string) {
	raw, err := os.ReadFile("testdata/" + helper + ".bash")
	f.must(err)
	src := f.read("scripts/" + name + ".sh")
	if !strings.Contains(src, marker) {
		f.Fatal("fixture insertion point missing")
	}
	f.write("scripts/"+name+".sh", strings.Replace(src, marker, string(raw)+"\n"+marker, 1))
}

func (f *fixture) one(pattern string) string {
	paths, err := filepath.Glob(f.path(pattern))
	f.must(err)
	if len(paths) != 1 {
		f.Fatal(fmt.Sprintf("expected one %s, got %v", pattern, paths))
	}
	return strings.TrimPrefix(paths[0], f.root+"/")
}

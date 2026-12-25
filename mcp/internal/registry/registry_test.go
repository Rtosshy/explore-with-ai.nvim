package registry

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"syscall"
	"testing"
	"time"
)

func TestDefaultDirXDG(t *testing.T) {
	state := t.TempDir()
	t.Setenv("XDG_STATE_HOME", state)
	t.Setenv("HOME", "")
	checkDefaultDir(t, state)
}

func TestDefaultDirEmptyXDG(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_STATE_HOME", "")
	checkDefaultDir(t, filepath.Join(home, ".local", "state"))
}

func TestDefaultDirUnsetXDG(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_STATE_HOME", "")
	if err := os.Unsetenv("XDG_STATE_HOME"); err != nil {
		t.Fatal(err)
	}
	checkDefaultDir(t, filepath.Join(home, ".local", "state"))
}

func checkDefaultDir(t testing.TB, state string) {
	t.Helper()
	got, err := DefaultDir()
	want := filepath.Join(state, "nvim", "explore-with-ai", "servers")
	if err != nil || got != want {
		t.Fatalf("DefaultDir() = %q, %v; want %q, nil", got, err, want)
	}
}

func TestDefaultDirMissingHome(t *testing.T) {
	t.Setenv("XDG_STATE_HOME", "")
	t.Setenv("HOME", "")
	if _, err := DefaultDir(); err == nil {
		t.Fatal("expected a home directory error")
	}
}

func writeFile(t testing.TB, dir, name, data string) string {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func register(t testing.TB, dir, cwd string, pid int, updated float64) Entry {
	t.Helper()
	socket := fmt.Sprintf("/tmp/nvim.%d", pid)
	data := fmt.Sprintf(`{"socket":%q,"pid":%d,"cwd":%q,"updated_at":%g}`, socket, pid, cwd, updated)
	writeFile(t, dir, fmt.Sprintf("%d.json", pid), data)
	return Entry{Socket: socket, PID: pid, CWD: cwd, UpdatedAt: updated}
}

func TestReadEntry(t *testing.T) {
	path := writeFile(t, t.TempDir(), "server.json",
		`{"socket":"127.0.0.1:61984","pid":2147483647,"cwd":"/","updated_at":0,"extra":{"a":1}}`)
	got, err := readEntry(path)
	want := Entry{Socket: "127.0.0.1:61984", PID: 2147483647, CWD: "/", UpdatedAt: 0}
	if err != nil || got != want {
		t.Fatalf("readEntry() = %+v, %v; want %+v, nil", got, err, want)
	}
}

func TestInvalidFieldsNeverReachLivenessCheck(t *testing.T) {
	for _, tc := range []struct {
		field  string
		values []any
	}{
		{"socket", []any{"", nil, 12}},
		{"cwd", []any{"", ".", nil, true}},
		{"pid", []any{nil, "1", 0, -1, 1.5, 2147483648, 4294967295}},
		{"updated_at", []any{nil, "1", false}},
	} {
		for _, value := range append(tc.values, "missing") {
			t.Run(fmt.Sprintf("%s=%v", tc.field, value), func(t *testing.T) {
				dir := t.TempDir()
				fields := map[string]any{"socket": "s", "cwd": dir, "pid": 1, "updated_at": 1}
				if value == "missing" {
					delete(fields, tc.field)
				} else {
					fields[tc.field] = value
				}
				data, err := json.Marshal(fields)
				if err != nil {
					t.Fatal(err)
				}
				writeFile(t, dir, "bad.json", string(data))
				got, err := candidates(dir, dir, func(pid int) error {
					t.Fatalf("unexpected liveness check for %d", pid)
					return nil
				})
				if err != nil || len(got) != 0 {
					t.Fatalf("got %v, %v; want no matches and no error", got, err)
				}
			})
		}
	}
}

func checkCandidates(t testing.TB, dir, cwd string, want ...Entry) {
	t.Helper()
	got, err := candidates(dir, cwd, func(int) error { return nil })
	if err != nil || !slices.Equal(got, want) {
		t.Fatalf("got %+v, %v; want %+v, nil", got, err, want)
	}
}

func TestCandidatesCurrentProcess(t *testing.T) {
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "override")
	dir := t.TempDir()
	want := register(t, dir, dir, os.Getpid(), 1)
	got, err := Candidates(dir, dir)
	if err != nil || !slices.Equal(got, []Entry{want}) {
		t.Fatalf("got %+v, %v; want [%+v], nil", got, err, want)
	}
}

func TestCandidatesDeadProcess(t *testing.T) {
	dir := t.TempDir()
	register(t, dir, dir, 1, 3)
	want := register(t, dir, dir, 2, 1)
	got, err := candidates(dir, dir, func(pid int) error {
		if pid == 1 {
			return syscall.ESRCH
		}
		return nil
	})
	if err != nil || !slices.Equal(got, []Entry{want}) {
		t.Fatalf("got %+v, %v; want [%+v], nil", got, err, want)
	}
	if _, err := os.Stat(filepath.Join(dir, "1.json")); err != nil {
		t.Fatal(err)
	}
}

func TestCandidatesOrder(t *testing.T) {
	dir := t.TempDir()
	old := register(t, dir, dir, 9, 1)
	first := register(t, dir, "/", 3, 1.5)
	second := register(t, dir, dir, 2, 1.5)
	checkCandidates(t, dir, dir, first, second, old)
}

func TestCandidatesMissingDirectory(t *testing.T) {
	cwd := t.TempDir()
	checkCandidates(t, filepath.Join(cwd, "missing"), cwd)
}

func TestCandidatesDirectoryReadError(t *testing.T) {
	dir := t.TempDir()
	if _, err := Candidates(writeFile(t, dir, "file", ""), dir); err == nil {
		t.Fatal("expected a directory read error")
	}
}

func TestCandidatesMissingCWD(t *testing.T) {
	dir := t.TempDir()
	if _, err := Candidates(dir, filepath.Join(dir, "missing")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expected a missing cwd error, got %v", err)
	}
}

func TestCandidatesMissingEntryCWD(t *testing.T) {
	dir := t.TempDir()
	register(t, dir, filepath.Join(dir, "missing"), 1, 2)
	checkCandidates(t, dir, dir, register(t, dir, dir, 2, 1))
}

func TestCandidatesIgnoreTemporaryFile(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "1.json.tmp", `{"socket":"s","cwd":"/","pid":1,"updated_at":1}`)
	checkCandidates(t, dir, dir)
}

func TestCandidatesMalformedFile(t *testing.T) {
	dir := t.TempDir()
	path := writeFile(t, dir, "bad.json", "{")
	checkCandidates(t, dir, dir, register(t, dir, dir, 1, 1))
	if data, err := os.ReadFile(path); err != nil || string(data) != "{" {
		t.Fatalf("malformed file changed: %q, %v", data, err)
	}
}

func symlink(t testing.TB, target, link string) string {
	t.Helper()
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	return link
}

func TestCandidatesUnreadableFile(t *testing.T) {
	dir := t.TempDir()
	symlink(t, "missing", filepath.Join(dir, "bad.json"))
	checkCandidates(t, dir, dir, register(t, dir, dir, 1, 1))
}

func subdir(t testing.TB, dir, name string) string {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestCandidatesAncestor(t *testing.T) {
	dir := t.TempDir()
	child := subdir(t, dir, "child")
	checkCandidates(t, dir, child, register(t, dir, dir, 1, 1))
}

func TestCandidatesRejectDescendant(t *testing.T) {
	dir := t.TempDir()
	register(t, dir, subdir(t, dir, "child"), 1, 1)
	checkCandidates(t, dir, dir)
}

func TestCandidatesRejectPartialComponent(t *testing.T) {
	dir := t.TempDir()
	register(t, dir, subdir(t, dir, "proj"), 1, 1)
	checkCandidates(t, dir, subdir(t, dir, "project"))
}

func TestCandidatesResolveEntrySymlink(t *testing.T) {
	dir := t.TempDir()
	link := symlink(t, dir, filepath.Join(t.TempDir(), "link"))
	checkCandidates(t, dir, dir, register(t, dir, link, 1, 1))
}

func TestCandidatesResolveCallerSymlink(t *testing.T) {
	dir := t.TempDir()
	link := symlink(t, dir, filepath.Join(t.TempDir(), "link"))
	checkCandidates(t, dir, link, register(t, dir, dir, 1, 1))
}

func TestCandidatesPermissionDeniedMeansAlive(t *testing.T) {
	dir := t.TempDir()
	want := register(t, dir, dir, 1, 1)
	got, err := candidates(dir, dir, func(int) error { return syscall.EPERM })
	if err != nil || !slices.Equal(got, []Entry{want}) {
		t.Fatalf("got %+v, %v; want [%+v], nil", got, err, want)
	}
}

func TestCandidatesRelativeCallerCWD(t *testing.T) {
	dir := t.TempDir()
	t.Chdir(dir)
	checkCandidates(t, dir, ".", register(t, dir, dir, 1, 1))
}

func TestCandidatesSkipFIFO(t *testing.T) {
	dir := t.TempDir()
	if err := syscall.Mkfifo(filepath.Join(dir, "1.json"), 0600); err != nil {
		t.Fatal(err)
	}
	want := register(t, dir, dir, os.Getpid(), 1)
	var got []Entry
	var err error
	done := make(chan struct{})
	go func() {
		got, err = Candidates(dir, dir)
		close(done)
	}()
	select {
	case <-done:
		if err != nil || !slices.Equal(got, []Entry{want}) {
			t.Fatalf("got %+v, %v; want [%+v], nil", got, err, want)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Candidates blocked on FIFO")
	}
}

func TestCandidatesFollowRegistrySymlink(t *testing.T) {
	dir, target := t.TempDir(), t.TempDir()
	want := register(t, target, dir, 1, 1)
	symlink(t, filepath.Join(target, "1.json"), filepath.Join(dir, "1.json"))
	checkCandidates(t, dir, dir, want)
}

func TestCandidatesCaseInsensitiveAncestor(t *testing.T) {
	dir := t.TempDir()
	project := subdir(t, dir, "Project")
	alias := filepath.Join(dir, "project")
	if _, err := os.Stat(alias); errors.Is(err, os.ErrNotExist) {
		t.Skip("case-sensitive volume")
	} else if err != nil {
		t.Fatal(err)
	}
	checkCandidates(t, dir, subdir(t, project, "child"), register(t, dir, alias, 1, 1))
}

func TestCandidatesReapedProcess(t *testing.T) {
	dir := t.TempDir()
	cmd := exec.Command("true")
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	register(t, dir, dir, cmd.ProcessState.Pid(), 1)
	got, err := Candidates(dir, dir)
	if err != nil || len(got) != 0 {
		t.Fatalf("got %+v, %v; want no matches and no error", got, err)
	}
}

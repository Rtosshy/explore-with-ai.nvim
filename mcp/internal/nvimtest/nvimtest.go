// Package nvimtest starts a headless Neovim with the explore-with-ai plugin
// on its runtimepath, for integration tests.
//
// It is test-only. It hands out *nvim.Nvim directly; production code must keep
// go-client types inside internal/nvimconn.
package nvimtest

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/neovim/go-client/nvim"
)

// Instance is a running headless Neovim.
type Instance struct {
	Socket string
	Nvim   *nvim.Nvim
}

// PluginRoot returns the repository root, which is the plugin's runtimepath entry.
func PluginRoot(t testing.TB) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("nvimtest: cannot locate source file")
	}
	// file = <root>/mcp/internal/nvimtest/nvimtest.go
	return filepath.Clean(filepath.Join(filepath.Dir(file), "..", "..", ".."))
}

// Start launches `nvim --headless --clean --listen <socket>` with the plugin
// prepended to runtimepath, connects to it, and stops it when the test ends.
// The test is skipped if nvim is not installed.
func Start(t testing.TB) *Instance {
	t.Helper()
	bin, err := exec.LookPath("nvim")
	if err != nil {
		// NOTE: a skip counts as a pass, so a CI job without nvim would report
		// success while never running these integration tests. When CI is set
		// up, fail here instead (e.g. t.Fatal when the CI env var is set).
		t.Skip("nvim not found in PATH")
	}

	// Unix socket paths are limited (~104 bytes on macOS), so avoid t.TempDir().
	dir, err := os.MkdirTemp("", "ewai")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	sock := filepath.Join(dir, "nvim.sock")

	root := PluginRoot(t)
	cmd := exec.Command(bin, "--headless", "--clean", "--listen", sock,
		"--cmd", "set runtimepath^="+root)
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatalf("nvimtest: start nvim: %v", err)
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})

	v, err := dialWithRetry(sock, 5*time.Second)
	if err != nil {
		t.Fatalf("nvimtest: %v", err)
	}
	t.Cleanup(func() { _ = v.Close() })

	return &Instance{Socket: sock, Nvim: v}
}

func dialWithRetry(sock string, timeout time.Duration) (*nvim.Nvim, error) {
	deadline := time.Now().Add(timeout)
	for {
		v, err := nvim.Dial(sock)
		if err == nil {
			return v, nil
		}
		if time.Now().After(deadline) {
			return nil, err
		}
		time.Sleep(20 * time.Millisecond)
	}
}

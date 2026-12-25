//go:build integration

package nvimtest

import "testing"

// TestStartLoadsPlugin is a self-test of the harness: it checks that Start
// launches nvim, connects, and puts the repository on runtimepath so the
// plugin can be required. It needs a real nvim, so it only runs with
// `-tags integration`.
func TestStartLoadsPlugin(t *testing.T) {
	inst := Start(t)

	var version string
	if err := inst.Nvim.ExecLua(`return require("explore_with_ai").version`, &version); err != nil {
		t.Fatalf("require explore_with_ai: %v", err)
	}
	if version == "" {
		t.Fatal("expected a non-empty plugin version")
	}
}

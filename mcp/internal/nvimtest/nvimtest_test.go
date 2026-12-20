package nvimtest

import "testing"

// TestStartLoadsPlugin checks that the headless nvim can require the plugin
// from the repository root.
func TestStartLoadsPlugin(t *testing.T) {
	inst := Start(t)

	var version string
	if err := inst.Nvim.ExecLua(`return require("read_with_ai").version`, &version); err != nil {
		t.Fatalf("require read_with_ai: %v", err)
	}
	if version == "" {
		t.Fatal("expected a non-empty plugin version")
	}
}

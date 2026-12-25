//go:build integration

package server

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimconn"
	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimtest"
)

func start(t *testing.T) (*mcp.ClientSession, *nvimtest.Instance, string) {
	t.Helper()
	instance := nvimtest.Start(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", instance.Socket)
	conn := nvimconn.New()
	t.Cleanup(func() { _ = conn.Close() })
	path := filepath.Join(t.TempDir(), "sample.lua")
	if err := os.WriteFile(path, []byte("local x = 1\nlocal y = x\nprint(x, y)\n"), 0600); err != nil {
		t.Fatal(err)
	}
	return connect(t, conn), instance, path
}

func eval[T comparable](t *testing.T, instance *nvimtest.Instance, lua string, want T) {
	t.Helper()
	var got T
	if err := instance.Nvim.ExecLua(lua, &got); err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Errorf("%s = %v, want %v", lua, got, want)
	}
}

func TestToolsWithNeovim(t *testing.T) {
	cs, instance, path := start(t)
	args := func(kv ...any) map[string]any {
		m := map[string]any{}
		for i := 0; i < len(kv); i += 2 {
			m[kv[i].(string)] = kv[i+1]
		}
		return m
	}
	for _, step := range []struct {
		tool string
		args map[string]any
		want string
	}{
		{"nvim_read", args("file", path, "start", 1, "end", 99), ":1-3 of 3\n1│local x = 1\n"},
		{"nvim_open", args("file", path, "line", 2), "sample.lua:2"},
		{"nvim_focus", args("ranges", []any{args("start", 3, "symbol", "x"), args("start", 1)}), `: 3 ("x" ×1), 1`},
		{"nvim_where", nil, "sample.lua:2 — cursor on \"local\"\nfocus: 3, 1 / annotations: 0"},
		{"nvim_read", args("start", 2, "end", 2), ":2 of 3\n2│local y = x\n"},
	} {
		res, text := callTool(t, cs, step.tool, step.args)
		if res.IsError || !strings.Contains(text, step.want) {
			t.Fatalf("%s = %q, want %q", step.tool, text, step.want)
		}
	}
	const marks = `return #vim.api.nvim_buf_get_extmarks(0, require("explore_with_ai.core.focus").ns, 0, -1, {})`
	var count int
	if err := instance.Nvim.ExecLua(marks, &count); err != nil || count == 0 {
		t.Errorf("highlights = %d, %v", count, err)
	}
	eval(t, instance, "return vim.bo.modified", false)
	eval(t, instance, "return vim.fn.undotree().seq_last", 0)
}

func TestToolErrorsWithNeovim(t *testing.T) {
	cs, _, path := start(t)
	res, text := callTool(t, cs, "nvim_open", map[string]any{"file": path + ".missing"})
	if !res.IsError || !strings.HasPrefix(text, "[FILE_NOT_FOUND]") {
		t.Errorf("missing file: %q", text)
	}
	callTool(t, cs, "nvim_open", map[string]any{"file": path})
	res, text = callTool(t, cs, "nvim_focus", map[string]any{"ranges": []any{map[string]any{"start": 1, "symbol": "zzz"}}})
	if !res.IsError || !strings.HasPrefix(text, "[SYMBOL_NOT_FOUND] Symbol not found: zzz (range 1 has 0 matches)") {
		t.Errorf("missing symbol: %q", text)
	}
	res, text = callTool(t, cs, "nvim_open", map[string]any{"file": path, "line": 4})
	if !res.IsError || !strings.HasPrefix(text, "[INVALID_ARGS] line:") {
		t.Errorf("line out of range: %q", text)
	}
}

func TestAnnotationsWithNeovim(t *testing.T) {
	cs, instance, path := start(t)
	type args = map[string]any
	check := func(tool string, arguments args, want string) {
		t.Helper()
		res, text := callTool(t, cs, tool, arguments)
		if res.IsError || !strings.Contains(text, want) {
			t.Fatalf("%s = %q, want %q", tool, text, want)
		}
	}
	const marks = `return #vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().explore_with_ai_annot_view, 0, -1, {})`
	check("nvim_open", args{"file": path}, "sample.lua")
	check("nvim_annotate", args{"line": 2, "text": "Copy x.", "focus": args{"ranges": []args{{"start": 2}}}}, "annotation 1 added above ")
	eval(t, instance, marks, 1)
	check("nvim_where", nil, "focus: 2 / annotations: 1")
	check("nvim_annotation_list", nil, "sample.lua:2: Copy x.")
	check("nvim_annotation_update", args{"id": 1, "text": "Initialize y."}, "annotation 1 updated")
	check("nvim_annotation_list", nil, "sample.lua:2: Initialize y.")
	check("nvim_annotation_remove", args{"id": 1}, "annotation 1 removed")
	check("nvim_annotation_list", nil, "There are no annotations.")
	eval(t, instance, marks, 0)

	check("nvim_annotate", args{"line": 3, "position": "below", "text": "Print both."}, "annotation 2 added below ")
	check("nvim_clear", args{"scope": "focus"}, "cleared focus")
	check("nvim_where", nil, "focus: none / annotations: 1")
	check("nvim_annotate", args{"line": 3, "position": "eol", "text": "Output"}, "annotation 3 added at the end of ")
	check("nvim_annotation_list", nil, "sample.lua:3: Output")
	eval(t, instance, marks, 2)
	check("nvim_clear", nil, "cleared focus and annotations")
	check("nvim_where", nil, "focus: none / annotations: 0")
	eval(t, instance, marks, 0)
	eval(t, instance, "return vim.bo.modified", false)
	eval(t, instance, "return vim.fn.undotree().seq_last", 0)
}

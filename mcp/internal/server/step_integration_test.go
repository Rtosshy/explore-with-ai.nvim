//go:build integration

package server

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimconn"
	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimtest"
)

func startGoModule(t testing.TB) (*mcp.ClientSession, *nvimtest.Instance) {
	t.Helper()
	return startGoFixture(t, 2, map[string]string{
		"go.mod": "module example.com/steps\n\ngo 1.22\n",
		"caller.go": `package steps
func caller() {
	println("日本語", middle())
}
func root() {
	first()
}
func first() {
	second()
}
func second() {
	third()
}
func third() {
	println(42)
}
`,
		"callee.go": `package steps
func middle() int {
	return leaf()
}
func leaf() int { return 42 }
`,
	})
}

func startGoFixture(t testing.TB, callerLine int, files map[string]string) (*mcp.ClientSession, *nvimtest.Instance) {
	t.Helper()
	if _, err := exec.LookPath("gopls"); err != nil {
		t.Skip("gopls not found in PATH")
	}
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for name, content := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("GOWORK", "off")
	t.Setenv("GOPROXY", "off")
	instance := nvimtest.Start(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", instance.Socket)
	conn := nvimconn.New()
	t.Cleanup(func() { _ = conn.Close() })
	cs := connect(t, conn)
	if res, text := callTool(t, cs, "nvim_open", map[string]any{"file": filepath.Join(dir, "caller.go"), "line": callerLine + 1}); res.IsError {
		t.Fatal(text)
	}
	attachGopls(t, instance, callerLine)
	return cs, instance
}

func attachGopls(t testing.TB, instance *nvimtest.Instance, functionLine int) {
	t.Helper()
	// Probe the function name immediately after "func "
	// without moving the cursor or relying on the plugin's position conversion.
	const start = `
local line = ...
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].filetype = "go"
local id = assert(vim.lsp.start({
  name = "gopls",
  cmd = { "gopls" },
  root_dir = vim.fs.dirname(vim.api.nvim_buf_get_name(buf)),
}))
local ready, pending = false, false
local ok = vim.wait(20000, function()
  if ready or pending then
    return ready
  end
  local client = vim.lsp.get_client_by_id(id)
  if not client or not client.initialized or not vim.lsp.buf_is_attached(buf, id) then
    return false
  end
  pending = client:request("textDocument/definition", {
    textDocument = { uri = vim.uri_from_bufnr(buf) },
    position = { line = line - 1, character = 5 },
  }, function(err, result)
    ready = not err and type(result) == "table" and next(result) ~= nil
    pending = false
  end, buf)
  return ready
end, 100)
return ok
`
	var ready bool
	if err := instance.Nvim.ExecLua(start, &ready, functionLine); err != nil {
		t.Fatal(err)
	}
	if !ready {
		t.Fatal("gopls did not attach and return a definition within 20 seconds")
	}
}

func TestStepInAndBackWithGopls(t *testing.T) {
	cs, instance := startGoModule(t)
	check := func(tool string, args map[string]any, want ...string) {
		t.Helper()
		res, text := callTool(t, cs, tool, args)
		if res.IsError {
			t.Fatalf("%s: %s", tool, text)
		}
		for _, part := range want {
			if !strings.Contains(text, part) {
				t.Fatalf("%s = %q, missing %q", tool, text, part)
			}
		}
		eval(t, instance, "return vim.bo.modified", false)
		eval(t, instance, "return vim.fn.undotree().seq_last", 0)
	}
	check("nvim_step_in", map[string]any{"symbol": "middle"}, "callee.go:2", "depth 1", "2│func middle() int {", "3│\treturn leaf()")
	attachGopls(t, instance, 2)
	check("nvim_where", nil, "callee.go:2", "step depth: 1")
	// Use a distinct range even if the Go parser is unavailable.
	check("nvim_focus", map[string]any{"ranges": []any{map[string]any{"start": 3, "end": 4}}}, "3-4")
	check("nvim_step_in", map[string]any{"symbol": "leaf", "line": 3}, "callee.go:5", "depth 2", "5│func leaf() int { return 42 }")
	check("nvim_step_out", nil, "callee.go:3", "depth 1", "focus: 3-4\n")
	check("nvim_where", nil, "callee.go:3", "focus: 3-4 /", "step depth: 1")
	check("nvim_step_out", nil, "caller.go:3", "depth 0", "focus: 3\n")
	check("nvim_where", nil, "caller.go:3", "focus: 3 /", "step depth: 0")
}

func TestReferencesWithGopls(t *testing.T) {
	cs, instance := startGoModule(t)
	where := func() string {
		t.Helper()
		res, text := callTool(t, cs, "nvim_where", nil)
		if res.IsError {
			t.Fatal(text)
		}
		return text
	}
	location := where()
	res, text := callTool(t, cs, "nvim_references", map[string]any{"symbol": "middle", "line": 3, "occurrence": 1})
	if res.IsError || !strings.HasPrefix(text, "1 reference\n") || !strings.Contains(text, `caller.go:3: println("日本語", middle())`) {
		t.Fatalf("references = %q", text)
	}
	if got := where(); got != location {
		t.Errorf("location changed from %q to %q", location, got)
	}
	eval(t, instance, "return vim.bo.modified", false)
	eval(t, instance, "return vim.fn.undotree().seq_last", 0)
}

func loadGoParser(t testing.TB, instance *nvimtest.Instance) {
	t.Helper()
	// --clean excludes the user's site directory. Load only the Go parser.
	const parser = `
if vim.treesitter.language.add("go") then return true end
local path = vim.fn.stdpath("data") .. "/site/parser/go.so"
if vim.fn.filereadable(path) == 0 then return false end
return vim.treesitter.language.add("go", { path = path })
`
	var available bool
	if err := instance.Nvim.ExecLua(parser, &available); err != nil {
		t.Fatal(err)
	}
	if !available {
		t.Skip("Go tree-sitter parser not installed")
	}
}

func viewChecker(t *testing.T, cs *mcp.ClientSession, instance *nvimtest.Instance) func(string, map[string]any, ...string) string {
	t.Helper()
	eval(t, instance, "vim.g.source_buf = vim.api.nvim_get_current_buf(); return vim.bo.modified", false)
	eval(t, instance, "return vim.fn.undotree().seq_last", 0)
	return func(tool string, args map[string]any, want ...string) string {
		t.Helper()
		res, text := callTool(t, cs, tool, args)
		if res.IsError {
			t.Fatalf("%s: %s", tool, text)
		}
		for _, part := range want {
			if !strings.Contains(text, part) {
				t.Fatalf("%s = %q, missing %q", tool, text, part)
			}
		}
		eval(t, instance, "return vim.bo[vim.g.source_buf].modified", false)
		eval(t, instance, "return vim.api.nvim_buf_call(vim.g.source_buf, function() return vim.fn.undotree().seq_last end)", 0)
		return text
	}
}

func TestExpandedViewWithGopls(t *testing.T) {
	cs, instance := startGoModule(t)
	loadGoParser(t, instance)
	check := viewChecker(t, cs, instance)
	check("nvim_expand", map[string]any{"symbol": "first", "line": 6}, "expanded [1] first", "depth 1", "9│\tsecond()")
	check("nvim_expand", map[string]any{"symbol": "second", "id": 1}, "expanded [2] second", "depth 2", "12│\tthird()")
	check("nvim_expand", map[string]any{"symbol": "third", "id": 2}, "expanded [3] third", "depth 3", "15│\tprintln(42)")
	check("nvim_where", nil, "caller.go:15", "view: [3] (depth 3, 3 open)")
	check("nvim_view_rows", nil, "[1] first", "[2] second", "[3] third", "15││ │ │ \tprintln(42)")
	check("nvim_collapse", map[string]any{"id": 2}, "[2]", "[3]", "1 open")
	check("nvim_where", nil, "caller.go:9", "view: [1] (depth 1, 1 open)")
	tree := check("nvim_view_rows", nil, "[1] first", "9││ \tsecond()")
	if strings.Contains(tree, "[2]") || strings.Contains(tree, "[3]") || strings.Contains(tree, "println(42)") {
		t.Fatalf("collapsed descendants still visible: %q", tree)
	}
	check("nvim_close_view", nil, "caller.go:3", "view: none")
	eval(t, instance, "return vim.api.nvim_get_current_buf() == vim.g.source_buf", true)
}

func TestRecursiveExpansionWithGopls(t *testing.T) {
	cs, instance := startGoFixture(t, 6, map[string]string{
		"go.mod":             "module example.com/steps\n\ngo 1.22\n\nrequire example.com/ext v1.0.0\n",
		"vendor/modules.txt": "# example.com/ext v1.0.0\n## explicit; go 1.22\nexample.com/ext\n",
		"vendor/example.com/ext/x.go": `package ext
func Value() int {
	return 42
}
`,
		"caller.go": `package steps
import (
	"errors"
	"example.com/ext"
)
func caller() {
	run()
}
func run() {
	walk(1)
	_ = errors.New("example")
	_ = ext.Value()
}
func walk(n int) {
	if n > 0 {
		walk(n - 1)
	}
}
`,
	})
	loadGoParser(t, instance)
	check := viewChecker(t, cs, instance)
	check("nvim_expand", map[string]any{"symbol": "run", "recursive": true})
	rows := check("nvim_view_rows", nil, "] run  ", "] walk  ",
		"││ \twalk(1)", "││ │ \t\twalk(n - 1)", "││ \t_ = errors.New(\"example\")", "││ \t_ = ext.Value()")
	if strings.Count(rows, "┌─ [") != 2 {
		t.Fatalf("expected only run and walk to expand once each: %s", rows)
	}

	check("nvim_close_view", nil)
	check("nvim_expand", map[string]any{"symbol": "run", "recursive": true, "scope": "all"})
	rows = check("nvim_view_rows", nil, "] walk  ", "] New  ", "errors.go:", "] Value  ", "vendor/example.com/ext/x.go:", "││ │ \treturn 42")
	if strings.Count(rows, "] walk  ") != 1 {
		t.Fatalf("recursive call expanded again: %s", rows)
	}
}

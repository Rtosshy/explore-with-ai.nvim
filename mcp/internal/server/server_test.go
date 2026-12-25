package server

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimconn"
)

type call struct {
	method string
	params any
}

type fakeDispatcher struct {
	calls  []call
	result any
	err    error
}

func (f *fakeDispatcher) Dispatch(_ context.Context, method string, params any) (any, error) {
	f.calls = append(f.calls, call{method, params})
	return f.result, f.err
}

func connect(t testing.TB, d Dispatcher) *mcp.ClientSession {
	t.Helper()
	serverT, clientT := mcp.NewInMemoryTransports()
	ss, err := New(d).Connect(t.Context(), serverT, nil)
	if err != nil {
		t.Fatal(err)
	}
	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "0"}, nil)
	cs, err := client.Connect(t.Context(), clientT, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = cs.Close()
		_ = ss.Wait()
	})
	return cs
}

func callTool(t testing.TB, cs *mcp.ClientSession, name string, args any) (*mcp.CallToolResult, string) {
	t.Helper()
	res, err := cs.CallTool(t.Context(), &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		t.Fatal(err)
	}
	if res.StructuredContent != nil {
		t.Fatalf("%s returned structuredContent: %#v", name, res.StructuredContent)
	}
	if len(res.Content) != 1 {
		t.Fatalf("got %d content items", len(res.Content))
	}
	return res, res.Content[0].(*mcp.TextContent).Text
}

var availableTools = []string{
	"nvim_annotate", "nvim_annotation_list", "nvim_annotation_remove", "nvim_annotation_update",
	"nvim_clear", "nvim_close_view", "nvim_collapse", "nvim_expand", "nvim_focus", "nvim_open", "nvim_read",
	"nvim_references", "nvim_step_in", "nvim_step_out", "nvim_view_rows", "nvim_where",
}

func TestListTools(t *testing.T) {
	f := &fakeDispatcher{}
	res, err := connect(t, f).ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tool := range res.Tools {
		names = append(names, tool.Name)
		if tool.OutputSchema != nil {
			t.Errorf("%s advertises an output schema", tool.Name)
		}
		a := tool.Annotations
		readOnly := tool.Name == "nvim_where" || tool.Name == "nvim_read" || tool.Name == "nvim_annotation_list" ||
			tool.Name == "nvim_references" || tool.Name == "nvim_view_rows"
		if a.ReadOnlyHint != readOnly || a.DestructiveHint == nil || *a.DestructiveHint || a.OpenWorldHint == nil || *a.OpenWorldHint {
			t.Errorf("%s has wrong annotations", tool.Name)
		}
		if tool.Title == "" || tool.Description == "" {
			t.Errorf("%s lacks a title or description", tool.Name)
		}
	}
	if !reflect.DeepEqual(names, availableTools) {
		t.Fatalf("tools = %v", names)
	}
	if len(f.calls) != 0 {
		t.Fatal("listing tools contacted Neovim")
	}
}

func TestInstructionsNameExactlyTheTools(t *testing.T) {
	got := connect(t, &fakeDispatcher{}).InitializeResult().Instructions
	for _, name := range availableTools {
		if !strings.Contains(got, name) {
			t.Errorf("instructions do not mention %s", name)
		}
	}
	for _, name := range regexp.MustCompile(`nvim_\w+`).FindAllString(got, -1) {
		if !slices.Contains(availableTools, name) {
			t.Errorf("instructions mention %s", name)
		}
	}
}

func TestCallTool(t *testing.T) {
	type object = map[string]any
	for _, tt := range []struct {
		tool, method string
		args, result object
		text         string
	}{
		{"nvim_where", "get_location", object{}, object{"file": "a.go", "line": int64(2)}, "a.go:2\nfocus: none"},
		{"nvim_read", "read_range", object{"file": "a.go", "start": 1.0, "end": 1.0},
			object{"file": "a.go", "start": int64(1), "end": int64(1), "total": int64(1), "lines": []any{"x"}}, "a.go:1 of 1\n1│x"},
		{"nvim_open", "open", object{"file": "a.go", "line": 2.0}, object{"file": "a.go", "line": int64(2), "col": int64(1)}, "opened a.go:2"},
		{"nvim_open", "open", object{"file": "a.go", "symbol": "f"}, object{"file": "a.go", "line": int64(2)}, "opened a.go:2"},
		{"nvim_open", "open", object{"file": "a.go", "line": 2.0, "symbol": "f"}, object{"file": "a.go", "line": int64(2)}, "opened a.go:2"},
		{"nvim_focus", "focus", object{"ranges": []any{object{"start": 1.0, "symbol": "x"}}},
			object{"file": "a.go", "ranges": []any{object{"start": int64(1), "end": int64(1), "words": []any{[]any{}}}}}, `focused a.go: 1 ("x" ×1)`},
		{"nvim_annotate", "annotate", object{"line": 306.0, "text": "Write output.", "position": "below",
			"focus": object{"ranges": []any{object{"start": 306.0, "end": 308.0, "symbol": "x", "occurrence": 2.0}}}},
			object{"id": int64(3), "file": "print.go", "line": int64(306), "position": "below"}, "annotation 3 added below print.go:306"},
		{"nvim_annotate", "annotate", object{"line": 306.0, "text": "Write output.", "position": "eol"},
			object{"id": int64(3), "file": "print.go", "line": int64(306), "position": "eol"}, "annotation 3 added at the end of print.go:306"},
		{"nvim_annotation_update", "update_annotation", object{"id": 3.0, "text": "New text"}, object{}, "annotation 3 updated"},
		{"nvim_annotation_remove", "remove_annotation", object{"id": 3.0}, object{}, "annotation 3 removed"},
		{"nvim_annotation_list", "list_annotations", object{}, object{"annotations": []any{
			object{"id": int64(3), "file": "print.go", "line": int64(306), "position": "above", "text": "Write output."},
		}}, "annotation 3 above print.go:306: Write output."},
		{"nvim_step_in", "step_in", object{"symbol": "Fprintln", "line": 307.0, "occurrence": 2.0},
			object{"file": "fmt/print.go", "line": int64(295), "symbol": "Fprintln", "depth": int64(1),
				"start": int64(295), "lines": []any{"func Fprintln() {}"}},
			"→ fmt/print.go:295 (Fprintln), depth 1\n295│func Fprintln() {}"},
		{"nvim_step_out", "step_out", object{}, object{"file": "a.go", "line": int64(5), "depth": int64(0)},
			"← a.go:5, depth 0\nfocus: none"},
		{"nvim_references", "references", object{"symbol": "f"},
			object{"total": int64(1), "references": []any{object{"file": "a.go", "line": int64(4), "text": "  f() "}}},
			"1 reference\na.go:4: f()"},
		{"nvim_expand", "expand", object{"symbol": "f", "line": 7.0, "occurrence": 2.0, "id": 0.0, "layout": "split", "recursive": true, "scope": "project", "max_depth": 3.0, "lines": object{"start": 4.0, "end": 9.0}},
			object{"id": int64(1), "symbol": "f", "file": "a.go", "line": int64(3), "depth": int64(1), "start": int64(4), "lines": []any{"g()"}},
			"expanded [1] f at a.go:3 (depth 1)\n4│g()"},
		{"nvim_collapse", "collapse", object{"id": 1.0}, object{"closed": []any{int64(1)}, "expansions": int64(0)}, "collapsed [1] (0 open)"},
		{"nvim_view_rows", "view_rows", object{"start": 3.0}, object{"rows": []any{object{"line": int64(9), "text": "f()"}}}, "9│f()"},
		{"nvim_close_view", "close_view", object{}, object{"file": "a.go", "line": int64(7)}, "a.go:7\nfocus: none / annotations: 0 / step depth: 0 / view: none"},
		{"nvim_clear", "clear", object{"scope": "annotations"}, object{}, "cleared annotations"},
	} {
		t.Run(tt.tool, func(t *testing.T) {
			f := &fakeDispatcher{result: tt.result}
			res, text := callTool(t, connect(t, f), tt.tool, tt.args)
			if res.IsError || !strings.HasPrefix(text, tt.text) {
				t.Fatalf("text = %q", text)
			}
			lines := strings.Split(text, "\n")
			if !strings.HasPrefix(lines[len(lines)-1], "next: ") {
				t.Errorf("no hint at the end of %q", text)
			}
			if !reflect.DeepEqual(f.calls, []call{{tt.method, tt.args}}) {
				t.Errorf("calls = %#v", f.calls)
			}
		})
	}
}

func TestOmittedArguments(t *testing.T) {
	f := &fakeDispatcher{result: map[string]any{}}
	if res, text := callTool(t, connect(t, f), "nvim_where", nil); res.IsError {
		t.Fatal(text)
	}
}

func TestInvalidArgumentsDoNotReachNeovim(t *testing.T) {
	for name, tt := range map[string]struct{ tool, args string }{
		"unknown argument":         {"nvim_where", `{"x": 1}`},
		"missing end":              {"nvim_read", `{"start": 1}`},
		"line zero":                {"nvim_open", `{"file": "a", "line": 0}`},
		"fraction":                 {"nvim_open", `{"file": "a", "line": 1.5}`},
		"string line":              {"nvim_open", `{"file": "a", "line": "1"}`},
		"no range":                 {"nvim_focus", `{"ranges": []}`},
		"empty symbol":             {"nvim_focus", `{"ranges": [{"start": 1, "symbol": ""}]}`},
		"unknown field":            {"nvim_focus", `{"ranges": [{"start": 1, "column": 2}]}`},
		"missing line":             {"nvim_annotate", `{"text":"x"}`},
		"missing text":             {"nvim_annotate", `{"line":1}`},
		"blank text":               {"nvim_annotate", `{"line":1,"text":"  "}`},
		"invalid position":         {"nvim_annotate", `{"line":1,"text":"x","position":"left"}`},
		"invalid focus":            {"nvim_annotate", `{"line":1,"text":"x","focus":{"ranges":[]}}`},
		"empty update":             {"nvim_annotation_update", `{"id":1,"text":""}`},
		"missing id":               {"nvim_annotation_update", `{"text":"x"}`},
		"zero id":                  {"nvim_annotation_remove", `{"id":0}`},
		"list argument":            {"nvim_annotation_list", `{"id":1}`},
		"empty open symbol":        {"nvim_open", `{"file":"a","symbol":""}`},
		"missing step symbol":      {"nvim_step_in", `{}`},
		"empty step symbol":        {"nvim_step_in", `{"symbol":""}`},
		"zero step line":           {"nvim_step_in", `{"symbol":"f","line":0}`},
		"step out argument":        {"nvim_step_out", `{"line":1}`},
		"missing reference symbol": {"nvim_references", `{"line":1}`},
		"zero occurrence":          {"nvim_references", `{"symbol":"f","occurrence":0}`},
		"missing expand symbol":    {"nvim_expand", `{}`},
		"empty expand symbol":      {"nvim_expand", `{"symbol":""}`},
		"negative expansion":       {"nvim_expand", `{"symbol":"f","id":-1}`},
		"zero expand line":         {"nvim_expand", `{"symbol":"f","line":0}`},
		"zero expand occurrence":   {"nvim_expand", `{"symbol":"f","occurrence":0}`},
		"non-boolean recursive":    {"nvim_expand", `{"symbol":"f","recursive":"yes"}`},
		"invalid expand scope":     {"nvim_expand", `{"symbol":"f","scope":"buffer"}`},
		"expand lines without end": {"nvim_expand", `{"symbol":"f","lines":{"start":1}}`},
		"zero expand lines start":  {"nvim_expand", `{"symbol":"f","lines":{"start":0,"end":3}}`},
		"zero expand max_depth":    {"nvim_expand", `{"symbol":"f","max_depth":0}`},
		"unsupported layout":       {"nvim_expand", `{"symbol":"f","layout":"overlay"}`},
		"missing collapse id":      {"nvim_collapse", `{}`},
		"collapse original":        {"nvim_collapse", `{"id":0}`},
		"zero view start":          {"nvim_view_rows", `{"start":0}`},
		"close argument":           {"nvim_close_view", `{"id":1}`},
		"unexpected column":        {"nvim_references", `{"symbol":"f","col":1}`},
		"invalid scope":            {"nvim_clear", `{"scope":"buffer"}`},
	} {
		t.Run(name, func(t *testing.T) {
			f := &fakeDispatcher{}
			res, text := callTool(t, connect(t, f), tt.tool, json.RawMessage(tt.args))
			if !res.IsError || text == "" || len(f.calls) != 0 {
				t.Fatalf("error = %v, text = %q, calls = %v", res.IsError, text, f.calls)
			}
		})
	}
}

func TestDispatchErrors(t *testing.T) {
	for _, tt := range []struct {
		err  error
		want string
	}{
		{&nvimconn.Error{Code: "FILE_NOT_FOUND", Message: "Cannot read x"}, "[FILE_NOT_FOUND] Cannot read x"},
		{
			&nvimconn.Error{Code: "SYMBOL_NOT_FOUND", Message: "Symbol not found: x", Data: map[string]any{"index": int64(2), "found": int64(3)}},
			"[SYMBOL_NOT_FOUND] Symbol not found: x (range 2 has 3 matches)\nhint: ",
		},
		{errors.New("broken reply"), "[INTERNAL] broken reply"},
	} {
		f := &fakeDispatcher{err: tt.err}
		res, text := callTool(t, connect(t, f), "nvim_where", nil)
		if !res.IsError || !strings.HasPrefix(text, tt.want) || len(f.calls) != 1 {
			t.Errorf("error = %v, text = %q, want %q", res.IsError, text, tt.want)
		}
	}
}

func TestNavigationErrors(t *testing.T) {
	type object = map[string]any
	candidates := object{"candidates": []any{
		object{"file": "a.go", "line": int64(3), "text": "  func f() {} "},
		object{"file": "b.go", "line": uint64(7), "text": "\tfunc f(x int) {}"},
	}}
	for _, tt := range []struct {
		tool, code string
		data       any
		want       []string
	}{
		{"nvim_step_in", "AMBIGUOUS", candidates, []string{"\na.go:3: func f() {}\nb.go:7: func f(x int) {}\nhint:", "choose one", "nvim_open"}},
		{"nvim_references", "NO_LSP", nil, []string{"nvim_read", "nvim_open"}},
		{"nvim_step_in", "NO_DEFINITION", nil, []string{"nvim_read", "nvim_open"}},
		{"nvim_step_in", "LSP_TIMEOUT", nil, []string{"language server may still be starting", "Try again"}},
		{"nvim_view_rows", "NO_VIEW", nil, []string{"nvim_expand"}},
		{"nvim_step_in", "VIEW_OPEN", nil, []string{"nvim_close_view"}},
		{"nvim_expand", "VIEW_STALE", nil, []string{"nvim_close_view", "nvim_expand"}},
		{"nvim_expand", "NOT_EXPANDABLE", nil, []string{"nvim_step_in"}},
		{"nvim_step_out", "STACK_EMPTY", nil, []string{"nothing to return to"}},
	} {
		t.Run(tt.code, func(t *testing.T) {
			f := &fakeDispatcher{err: &nvimconn.Error{Code: tt.code, Message: "failed", Data: tt.data}}
			args := object{}
			if tt.tool != "nvim_step_out" && tt.tool != "nvim_view_rows" {
				args["symbol"] = "f"
			}
			res, text := callTool(t, connect(t, f), tt.tool, args)
			if !res.IsError || !strings.HasPrefix(text, "["+tt.code+"] failed\n") || !strings.Contains(text, "\nhint: ") || len(f.calls) != 1 {
				t.Fatalf("error = %v, text = %q, calls = %v", res.IsError, text, f.calls)
			}
			for _, want := range tt.want {
				if !strings.Contains(text, want) {
					t.Errorf("%q missing from %q", want, text)
				}
			}
		})
	}
}

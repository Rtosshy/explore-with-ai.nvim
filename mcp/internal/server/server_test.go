package server

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"regexp"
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
	if len(res.Content) != 1 {
		t.Fatalf("got %d content items", len(res.Content))
	}
	return res, res.Content[0].(*mcp.TextContent).Text
}

var phaseOne = []string{"nvim_focus", "nvim_open", "nvim_read", "nvim_where"}

func TestListTools(t *testing.T) {
	f := &fakeDispatcher{}
	res, err := connect(t, f).ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tool := range res.Tools {
		names = append(names, tool.Name)
		a := tool.Annotations
		readOnly := tool.Name == "nvim_where" || tool.Name == "nvim_read"
		if a.ReadOnlyHint != readOnly || a.DestructiveHint == nil || *a.DestructiveHint || a.OpenWorldHint == nil || *a.OpenWorldHint {
			t.Errorf("%s has wrong annotations", tool.Name)
		}
		if tool.Title == "" || tool.Description == "" {
			t.Errorf("%s lacks a title or description", tool.Name)
		}
	}
	if !reflect.DeepEqual(names, phaseOne) {
		t.Fatalf("tools = %v", names)
	}
	if len(f.calls) != 0 {
		t.Fatal("listing tools contacted Neovim")
	}
}

func TestInstructionsNameExactlyTheTools(t *testing.T) {
	got := connect(t, &fakeDispatcher{}).InitializeResult().Instructions
	for _, name := range phaseOne {
		if !strings.Contains(got, name) {
			t.Errorf("instructions do not mention %s", name)
		}
	}
	for _, name := range regexp.MustCompile(`nvim_\w+`).FindAllString(got, -1) {
		if !strings.Contains(strings.Join(phaseOne, " "), name) {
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
		{"nvim_focus", "focus", object{"ranges": []any{object{"start": 1.0, "symbol": "x"}}},
			object{"file": "a.go", "ranges": []any{object{"start": int64(1), "end": int64(1), "words": []any{[]any{}}}}}, `focused a.go: 1 ("x" ×1)`},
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
			got, _ := json.Marshal(res.StructuredContent)
			want, _ := json.Marshal(tt.result)
			if string(got) != string(want) {
				t.Errorf("structured = %s, want %s", got, want)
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
		"unknown argument": {"nvim_where", `{"x": 1}`},
		"missing end":      {"nvim_read", `{"start": 1}`},
		"line zero":        {"nvim_open", `{"file": "a", "line": 0}`},
		"fraction":         {"nvim_open", `{"file": "a", "line": 1.5}`},
		"string line":      {"nvim_open", `{"file": "a", "line": "1"}`},
		"no range":         {"nvim_focus", `{"ranges": []}`},
		"empty symbol":     {"nvim_focus", `{"ranges": [{"start": 1, "symbol": ""}]}`},
		"unknown field":    {"nvim_focus", `{"ranges": [{"start": 1, "column": 2}]}`},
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
		if !res.IsError || !strings.HasPrefix(text, tt.want) || res.StructuredContent != nil || len(f.calls) != 1 {
			t.Errorf("error = %v, text = %q, want %q", res.IsError, text, tt.want)
		}
	}
}

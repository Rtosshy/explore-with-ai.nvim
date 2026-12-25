package format

import (
	"encoding/json"
	"regexp"
	"strings"
	"testing"
)

func TestCode(t *testing.T) {
	for _, tt := range []struct {
		name  string
		start int
		lines []string
		want  string
	}{
		{"nil", 1, nil, ""},
		{"empty", 1, []string{}, ""},
		{"single", 295, []string{"func Fprintln()"}, "295│func Fprintln()"},
		{"alignment", 9, []string{"a", "b"}, " 9│a\n10│b"},
		{"blank line", 98, []string{"a", "", "b"}, " 98│a\n 99│\n100│b"},
		{"whitespace", 1, []string{"\t  return  "}, "1│\t  return  "},
		{"literal text", 2, []string{"λ│%s"}, "2│λ│%s"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if got := Code(tt.start, tt.lines); got != tt.want {
				t.Fatalf("Code() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestLocationString(t *testing.T) {
	for _, tt := range []struct {
		name string
		loc  Location
		want string
	}{
		{"function", Location{"fmt/print.go", 295, "Fprintln"}, "fmt/print.go:295 func Fprintln"},
		{"no symbol", Location{"fmt/print.go", 295, ""}, "fmt/print.go:295"},
		{"unchanged path", Location{"/src/../fmt/print.go", 1, ""}, "/src/../fmt/print.go:1"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if got := tt.loc.String(); got != tt.want {
				t.Fatalf("String() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestLocationJSON(t *testing.T) {
	got, err := json.Marshal(Location{"fmt/print.go", 295, "Fprintln"})
	if err != nil {
		t.Fatal(err)
	}
	const want = `{"file":"fmt/print.go","line":295,"symbol":"Fprintln"}`
	if string(got) != want {
		t.Fatalf("Marshal() = %s, want %s", got, want)
	}
}

func TestError(t *testing.T) {
	for _, tt := range []struct {
		code, message, hint string
	}{
		{"NOT_CONNECTED", "no socket", "check that Neovim is running with explore-with-ai.nvim loaded"},
		{"PROTOCOL_MISMATCH", "wrong version", "use matching versions of the plugin and MCP server"},
		{"INVALID_ARGS", "start must be positive", "correct the argument named in the message and retry"},
		{"FILE_NOT_FOUND", "missing main.go", ""},
		{"WINDOW_FIXED", "pinned to a.go", "ask the user to close that window or to unset 'winfixbuf' in it"},
		{"SYMBOL_NOT_FOUND", "missing Println", "use nvim_read to check the symbol and line range"},
		{"NO_LSP", "no client", "the language server may still be starting. Retry shortly. If it remains unavailable, use nvim_read and nvim_open to navigate manually"},
		{"INTERNAL", "unexpected %s", ""},
	} {
		t.Run(tt.code, func(t *testing.T) {
			want := "[" + tt.code + "] " + tt.message
			if tt.hint != "" {
				want += "\nhint: " + tt.hint
			}
			if got := Error(tt.code, tt.message); got != want {
				t.Fatalf("Error() = %q, want %q", got, want)
			}
		})
	}
}

func TestNextHint(t *testing.T) {
	for _, tt := range []struct{ tool, suggested string }{
		{"nvim_where", "nvim_focus"},
		{"nvim_read", "nvim_focus"},
		{"nvim_open", "nvim_annotate"},
		{"nvim_focus", "nvim_annotate"},
		{"nvim_annotate", "nvim_step_in"},
		{"nvim_step_in", "nvim_step_out"},
		{"nvim_step_out", "nvim_focus"},
		{"nvim_references", "nvim_open"},
		{"nvim_expand", "nvim_view_rows"},
		{"nvim_collapse", "nvim_view_rows"},
		{"nvim_view_rows", "nvim_collapse"},
		{"nvim_close_view", "nvim_focus"},
		{"nvim_annotation_update", "nvim_annotation_list"},
		{"nvim_annotation_remove", "nvim_where"},
		{"nvim_annotation_list", "nvim_annotation_update"},
		{"nvim_clear", "nvim_where"},
	} {
		t.Run(tt.tool, func(t *testing.T) {
			got := NextHint(tt.tool)
			if !strings.HasPrefix(got, "next: ") || strings.ContainsAny(got, "\r\n") || !strings.Contains(got, tt.suggested) {
				t.Fatalf("expected a one-line suggestion for %s, got %q", tt.suggested, got)
			}
		})
	}
}

func TestNextHintUnknownTool(t *testing.T) {
	if got := NextHint("nvim_unknown"); got != "" {
		t.Fatalf("NextHint() = %q, want empty string", got)
	}
}

func TestHintsOnlyNameAvailableTools(t *testing.T) {
	toolName := regexp.MustCompile(`nvim_[a-zA-Z0-9_]+`)
	for _, hint := range []string{
		NextHint("nvim_where"), NextHint("nvim_read"), NextHint("nvim_open"), NextHint("nvim_focus"),
		NextHint("nvim_annotate"), NextHint("nvim_annotation_list"), NextHint("nvim_annotation_update"),
		NextHint("nvim_annotation_remove"), NextHint("nvim_clear"),
		NextHint("nvim_step_in"), NextHint("nvim_step_out"), NextHint("nvim_references"),
		NextHint("nvim_expand"), NextHint("nvim_collapse"), NextHint("nvim_view_rows"), NextHint("nvim_close_view"),
		Error("NO_VIEW", ""), Error("VIEW_OPEN", ""), Error("VIEW_STALE", ""), Error("NOT_EXPANDABLE", ""),
		Error("NO_LSP", ""), Error("NO_DEFINITION", ""), Error("AMBIGUOUS", ""), Error("STACK_EMPTY", ""), Error("LSP_TIMEOUT", ""),
		Error("NOT_CONNECTED", ""), Error("PROTOCOL_MISMATCH", ""), Error("INVALID_ARGS", ""),
		Error("FILE_NOT_FOUND", ""), Error("SYMBOL_NOT_FOUND", ""),
	} {
		for _, tool := range toolName.FindAllString(hint, -1) {
			switch tool {
			case "nvim_where", "nvim_read", "nvim_open", "nvim_focus",
				"nvim_annotate", "nvim_annotation_list", "nvim_annotation_update", "nvim_annotation_remove", "nvim_clear",
				"nvim_step_in", "nvim_step_out", "nvim_references",
				"nvim_expand", "nvim_collapse", "nvim_view_rows", "nvim_close_view":
			default:
				t.Errorf("unexpected tool %q in %q", tool, hint)
			}
		}
	}
}

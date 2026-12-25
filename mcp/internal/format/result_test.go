package format

import (
	"math"
	"strings"
	"testing"
)

type fields = map[string]any

func TestWhere(t *testing.T) {
	const idle = "\nfocus: none / annotations: 0 / step depth: 0 / view: none"
	for _, tt := range []struct {
		name   string
		result fields
		want   string
	}{
		{"all", fields{
			"file": "print.go", "line": int64(307), "symbol": "Println", "word": "Fprintln",
			"annotations": int64(1), "depth": uint64(2),
			"focus": fields{"file": "print.go", "ranges": []any{
				fields{"start": int64(306), "end": int64(308)}, fields{"start": int64(320), "end": int64(320)},
			}},
		}, "print.go:307 (func Println) — cursor on \"Fprintln\"\nfocus: 306-308, 320 / annotations: 1 / step depth: 2 / view: none"},
		{"unnamed", fields{"file": "", "line": int64(1)}, "[No Name]:1" + idle},
		{"focus in another file", fields{
			"file": "a.go", "line": int64(1),
			"focus": fields{"file": "b.go", "ranges": []any{fields{"start": int64(2), "end": int64(2)}}},
		}, "a.go:1\nfocus: b.go 2 / annotations: 0 / step depth: 0 / view: none"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if got := Where(nil, tt.result); got != tt.want {
				t.Fatalf("got %q, want %q", got, tt.want)
			}
		})
	}
}

func TestRead(t *testing.T) {
	result := fields{"file": "a.go", "start": int64(9), "end": int64(10), "total": int64(20), "lines": []any{"a", "b"}}
	const want = "a.go:9-10 of 20\n 9│a\n10│b"
	if got := Read(nil, result); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
	result["next"] = int64(11)
	if got := Read(fields{"end": 17.0}, result); got != want+"\ncut here: call nvim_read with start = 11 and end = 17" {
		t.Fatalf("got %q", got)
	}
}

func TestOpen(t *testing.T) {
	got := Open(nil, fields{"file": "a.go", "line": int64(3), "symbol": "main"})
	if got != "opened a.go:3 (func main)" {
		t.Fatalf("got %q", got)
	}
}

func TestFocus(t *testing.T) {
	args := fields{"ranges": []any{fields{"start": 1.0, "symbol": "x"}, fields{"start": 5.0}}}
	result := fields{"file": "a.go", "ranges": []any{
		fields{"start": int64(1), "end": int64(3), "words": []any{[]any{}, []any{}}},
		fields{"start": int64(5), "end": int64(5), "words": []any{}},
	}}
	if got := Focus(args, result); got != `focused a.go: 1-3 ("x" ×2), 5` {
		t.Fatalf("got %q", got)
	}
}

func TestErrorDetail(t *testing.T) {
	got := ErrorDetail("SYMBOL_NOT_FOUND", fields{"index": int64(2), "found": int64(1)})
	if got != " (range 2 has 1 matches)" {
		t.Fatalf("got %q", got)
	}
	for _, data := range []any{nil, "x", fields{}} {
		if got := ErrorDetail("SYMBOL_NOT_FOUND", data); got != "" {
			t.Fatalf("got %q for %v", got, data)
		}
	}
}

func TestFormattersAcceptOddResults(t *testing.T) {
	odd := []any{nil, "x", true, -1.5, math.MaxFloat64, uint64(math.MaxUint64), []any{nil, 1}, fields{"start": "x"}}
	for name, render := range map[string]func(_, _ map[string]any) string{
		"expand": Expand, "collapse": Collapse, "view_rows": ViewRows,
		"step_in": StepIn, "step_out": StepOut, "references": References,
		"where": Where, "read": Read, "open": Open, "focus": Focus,
		"annotate": Annotate, "list": AnnotationList, "update": AnnotationUpdate, "remove": AnnotationRemove, "clear": Clear,
	} {
		for _, value := range odd {
			result := fields{}
			for _, key := range []string{"file", "line", "symbol", "word", "focus", "ranges", "lines", "start", "end", "next", "total", "annotations", "hidden", "id", "text", "position", "scope", "depth", "references", "view", "closed", "rows", "expansions"} {
				result[key] = value
			}
			if got := render(result, result); strings.TrimSpace(got) == "" {
				t.Errorf("%s returned nothing for %v", name, value)
			}
		}
		if got := render(nil, nil); strings.TrimSpace(got) == "" {
			t.Errorf("%s returned nothing for nil", name)
		}
	}
}

func TestAnnotate(t *testing.T) {
	result := fields{"id": uint64(3), "file": "print.go", "line": int64(306), "position": "above", "hidden": false}
	if got := Annotate(nil, result); got != "annotation 3 added above print.go:306" {
		t.Fatalf("got %q", got)
	}
}

func TestEndOfLineAnnotation(t *testing.T) {
	note := fields{"id": int64(3), "file": "print.go", "line": int64(306), "position": "eol", "text": "text"}
	if got := Annotate(nil, note); got != "annotation 3 added at the end of print.go:306" {
		t.Fatalf("got %q", got)
	}
	if got := AnnotationList(nil, fields{"annotations": []any{note}}); got != "annotation 3 at the end of print.go:306: text" {
		t.Fatalf("got %q", got)
	}
}

func TestHiddenAnnotations(t *testing.T) {
	for name, render := range map[string]func(_, _ map[string]any) string{"annotate": Annotate, "list": AnnotationList, "update": AnnotationUpdate} {
		t.Run(name, func(t *testing.T) {
			got := render(nil, fields{"hidden": true})
			if !strings.Contains(got, "user has hidden annotations") || !strings.Contains(got, "Do not ask the user to look") {
				t.Fatalf("missing visibility warning in %q", got)
			}
		})
	}
}

func TestAnnotationList(t *testing.T) {
	result := fields{"annotations": []any{
		fields{"id": int64(3), "file": "print.go", "line": int64(306), "position": "above", "text": "First\nline two"},
		fields{"id": uint64(7), "file": "main.go", "line": int64(2), "position": "below", "text": "Second"},
	}}
	const want = "annotation 3 above print.go:306: First\nline two\nannotation 7 below main.go:2: Second"
	if got := AnnotationList(nil, result); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestEmptyAnnotationList(t *testing.T) {
	if got := AnnotationList(nil, fields{"annotations": []any{}}); got != "There are no annotations." {
		t.Fatalf("got %q", got)
	}
}

func TestClear(t *testing.T) {
	for _, tt := range []struct {
		args fields
		want string
	}{
		{fields{}, "cleared focus and annotations"},
		{fields{"scope": "all"}, "cleared focus and annotations"},
		{fields{"scope": "focus"}, "cleared focus"},
		{fields{"scope": "annotations"}, "cleared annotations"},
	} {
		if got := Clear(tt.args, nil); got != tt.want {
			t.Errorf("Clear(%v) = %q, want %q", tt.args, got, tt.want)
		}
	}
}

func TestStepInTypeDefinition(t *testing.T) {
	got := StepIn(nil, fields{"file": "a.go", "line": int64(1), "symbol": "User",
		"start": int64(1), "lines": []any{"type User struct{}"}})
	if got != "→ a.go:1 (User), depth 0\n1│type User struct{}" {
		t.Fatalf("got %q", got)
	}
}

func TestStepInTruncatedRange(t *testing.T) {
	got := StepIn(nil, fields{"file": "a.go", "line": int64(10), "depth": uint64(2),
		"start": int64(9), "total": int64(900), "lines": []any{"// f", "func f() {"}, "next": int64(11)})
	const want = "→ a.go:10, depth 2\n 9│// f\n10│func f() {\ncut here: call nvim_read with start = 11 and end = 510"
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestStepOutRestoredFocus(t *testing.T) {
	got := StepOut(nil, fields{"file": "main.go", "line": int64(7), "symbol": "main", "depth": int64(1),
		"focus": fields{"file": "main.go", "ranges": []any{fields{"start": int64(6), "end": int64(8)}, fields{"start": int64(10)}}}})
	if got != "← main.go:7 (func main), depth 1\nfocus: 6-8, 10" {
		t.Fatalf("got %q", got)
	}
}

func TestReferencesTruncated(t *testing.T) {
	got := References(nil, fields{"total": int64(110), "references": []any{
		fields{"file": "a.go", "line": int64(2), "text": "\tf()  "},
		fields{"file": "b.go", "line": int64(3), "text": "  return f()"},
	}})
	if got != "110 references (2 shown)\na.go:2: f()\nb.go:3: return f()" {
		t.Fatalf("got %q", got)
	}
}

func TestReferencesEmpty(t *testing.T) {
	if got := References(nil, fields{"total": int64(0), "references": []any{}}); got != "0 references" {
		t.Fatalf("got %q", got)
	}
}

func TestAmbiguousOddCandidates(t *testing.T) {
	for _, data := range []any{nil, "x", fields{"candidates": true}, fields{"candidates": []any{nil, 1, "x"}}} {
		if got := ErrorDetail("AMBIGUOUS", data); got != "" {
			t.Errorf("got %q for %v", got, data)
		}
	}
}

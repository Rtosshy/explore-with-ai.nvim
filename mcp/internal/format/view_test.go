package format

import (
	"strings"
	"testing"
)

func TestWhereViewDepthIsIndependentOfStepDepth(t *testing.T) {
	got := Where(nil, fields{"depth": int64(1), "view": fields{"id": uint64(7), "depth": int64(2), "expansions": int64(4)}})
	if !strings.HasSuffix(got, "step depth: 1 / view: [7] (depth 2, 4 open)") {
		t.Fatal(got)
	}
}

func TestWhereViewRemainsOpenAtRoot(t *testing.T) {
	got := Where(nil, fields{"view": fields{"id": int64(0), "depth": int64(0), "expansions": int64(0)}})
	if !strings.HasSuffix(got, "view: [0] (depth 0, 0 open)") {
		t.Fatal(got)
	}
}

func TestExpandUsesBodyLineNumbers(t *testing.T) {
	got := Expand(nil, fields{"id": int64(4), "symbol": "f", "file": "lib/a.go", "line": int64(8),
		"depth": int64(2), "start": int64(9), "lines": []any{"\tg()", "\th()"}})
	if got != "expanded [4] f at lib/a.go:8 (depth 2)\n 9│\tg()\n10│\th()" {
		t.Fatal(got)
	}
}

func TestExpandContinuationNamesSourceFile(t *testing.T) {
	got := Expand(nil, fields{"file": "a b.go", "next": int64(510)})
	if !strings.Contains(got, `nvim_read with file = "a b.go", start = 510 and end = 1009`) {
		t.Fatal(got)
	}
}

func TestCollapseShowsAllClosedIDs(t *testing.T) {
	got := Collapse(nil, fields{"closed": []any{int64(2), uint64(5)}, "expansions": uint64(1)})
	if got != "collapsed [2], [5] (1 open)" {
		t.Fatal(got)
	}
}

func viewRow(id, line int64, text string) fields {
	return fields{"id": id, "line": line, "text": text}
}

func TestViewRowsAlignsByWidestSourceLine(t *testing.T) {
	got := ViewRows(nil, fields{"rows": []any{viewRow(0, 100, "f()"), viewRow(1, 3, "\tg()"), viewRow(0, 101, "}")},
		"expansions": []any{fields{"id": int64(1), "depth": int64(1), "symbol": "f", "file": "a.go", "line": int64(2)}}})
	if got != "100│f()\n   ┌─ [1] f  a.go:2\n  3││ \tg()\n101│}" {
		t.Fatal(got)
	}
}

func TestViewRowsPageStartsInsideNestedCall(t *testing.T) {
	got := ViewRows(nil, fields{"start": int64(501), "rows": []any{viewRow(8, 5, "g()"), viewRow(2, 4, "h()")},
		"expansions": []any{
			fields{"id": int64(8), "parent": int64(2), "depth": int64(2), "symbol": "f", "file": "a.go", "line": int64(4)},
			fields{"id": int64(2), "depth": int64(1), "symbol": "f", "file": "b.go", "line": int64(2)},
		}})
	if got != " ┌─ [2] f  b.go:2\n │ ┌─ [8] f  a.go:4\n5││ │ g()\n4││ h()" {
		t.Fatal(got)
	}
}

func TestViewRowsContinuationUsesViewOffset(t *testing.T) {
	got := ViewRows(nil, fields{"rows": []any{viewRow(0, 72, "x")}, "next": uint64(501)})
	if got != "72│x\ncut here: call nvim_view_rows with start = 501 for the rest" {
		t.Fatal(got)
	}
}

func TestViewRowsEmpty(t *testing.T) {
	if got := ViewRows(nil, fields{"rows": []any{}}); got != "There are no rows in this view." {
		t.Fatal(got)
	}
}

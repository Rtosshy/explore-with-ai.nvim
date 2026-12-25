package format

import (
	"fmt"
	"strconv"
	"strings"
)

// Expand distinguishes the definition line from the first line of the body.
func Expand(_, result map[string]any) string {
	text := fmt.Sprintf("expanded [%d] %s at %s:%d (depth %d)\n%s",
		integer(result["id"]), str(result["symbol"]), filename(result["file"]),
		integer(result["line"]), integer(result["depth"]), numberedLines(result))
	if next := integer(result["next"]); next > 0 {
		// The reading window contains the view, so nvim_read needs a file.
		text += fmt.Sprintf("\ncut here: call nvim_read with file = %q, start = %d and end = %d for more",
			str(result["file"]), next, next+499)
	}
	return text
}

// Collapse includes nested expansions removed with the requested one.
func Collapse(_, result map[string]any) string {
	var ids []string
	for _, id := range list(result["closed"]) {
		ids = append(ids, fmt.Sprintf("[%d]", integer(id)))
	}
	return fmt.Sprintf("collapsed %s (%d open)", strings.Join(ids, ", "), integer(result["expansions"]))
}

// ViewRows keeps source line numbers in view order.
func ViewRows(_, result map[string]any) string {
	rows := list(result["rows"])
	if len(rows) == 0 {
		return "There are no rows in this view."
	}
	width := 0
	for _, row := range rows {
		width = max(width, len(strconv.Itoa(integer(object(row)["line"]))))
	}
	expansions := make(map[int]map[string]any)
	for _, item := range list(result["expansions"]) {
		e := object(item)
		expansions[integer(e["id"])] = e
	}

	var out strings.Builder
	// A page may begin inside a child before any of its parents' rows.
	prefixes := make(map[int]string)
	var showHeader func(int)
	showHeader = func(id int) {
		e := expansions[id]
		if _, shown := prefixes[id]; id == 0 || e == nil || shown {
			return
		}
		// A valid depth cannot exceed the number of expansions.
		depth := min(max(integer(e["depth"]), 0), len(expansions))
		prefixes[id] = strings.Repeat("│ ", depth)
		showHeader(integer(e["parent"]))
		fmt.Fprintf(&out, "%*s%s┌─ [%d] %s  %s:%d\n", width, "", strings.TrimSuffix(prefixes[id], "│ "),
			id, str(e["symbol"]), filename(e["file"]), integer(e["line"]))
	}
	for _, item := range rows {
		row := object(item)
		id := integer(row["id"])
		showHeader(id)
		fmt.Fprintf(&out, "%*d│%s%s\n", width, integer(row["line"]), prefixes[id], str(row["text"]))
	}
	if next := integer(result["next"]); next > 0 {
		fmt.Fprintf(&out, "cut here: call nvim_view_rows with start = %d for the rest", next)
	}
	return strings.TrimSuffix(out.String(), "\n")
}

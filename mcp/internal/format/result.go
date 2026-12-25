package format

import (
	"fmt"
	"math"
	"strconv"
	"strings"
)

// Results arrive as decoded MessagePack. The accessors below return a zero
// value for anything missing or of another type, so that an unexpected reply
// still gives readable text.

func object(value any) map[string]any {
	m, _ := value.(map[string]any)
	return m
}

func list(value any) []any {
	l, _ := value.([]any)
	return l
}

func str(value any) string {
	s, _ := value.(string)
	return s
}

func integer(value any) int {
	switch n := value.(type) {
	case int64:
		return int(n)
	case uint64:
		if n <= math.MaxInt64 {
			return int(n)
		}
	case float64:
		if n == math.Trunc(n) && math.Abs(n) < 1<<53 {
			return int(n)
		}
	}
	return 0
}

func filename(value any) string {
	if name := str(value); name != "" {
		return name
	}
	return "[No Name]"
}

func lineRange(value any) string {
	r := object(value)
	start, end := integer(r["start"]), integer(r["end"])
	if end <= start {
		return strconv.Itoa(start)
	}
	return fmt.Sprintf("%d-%d", start, end)
}

func position(result map[string]any) string {
	text := fmt.Sprintf("%s:%d", filename(result["file"]), integer(result["line"]))
	if symbol := str(result["symbol"]); symbol != "" {
		text += " (func " + symbol + ")"
	}
	return text
}

// Where renders the result of get_location.
func Where(_, result map[string]any) string {
	text := position(result)
	if word := str(result["word"]); word != "" {
		text += fmt.Sprintf(" — cursor on %q", word)
	}
	focus := "none"
	if current := object(result["focus"]); current != nil {
		var ranges []string
		for _, r := range list(current["ranges"]) {
			ranges = append(ranges, lineRange(r))
		}
		focus = strings.Join(ranges, ", ")
		if str(current["file"]) != str(result["file"]) {
			focus = filename(current["file"]) + " " + focus
		}
	}
	return text + fmt.Sprintf("\nfocus: %s / annotations: %d / step depth: %d / view: none",
		focus, integer(result["annotations"]), integer(result["depth"]))
}

// Read renders the result of read_range.
func Read(_, result map[string]any) string {
	var lines []string
	for _, line := range list(result["lines"]) {
		lines = append(lines, str(line))
	}
	text := fmt.Sprintf("%s:%s of %d\n%s", filename(result["file"]), lineRange(result),
		integer(result["total"]), Code(integer(result["start"]), lines))
	if next := integer(result["next"]); next > 0 {
		text += fmt.Sprintf("\ncut here: call nvim_read with start = %d for the rest", next)
	}
	return text
}

// Open renders the result of open.
func Open(_, result map[string]any) string {
	return "opened " + position(result)
}

// Focus renders the result of focus. Its ranges are in the order of the
// arguments, which hold the symbols.
func Focus(args, result map[string]any) string {
	asked := list(args["ranges"])
	var ranges []string
	for i, r := range list(result["ranges"]) {
		text := lineRange(r)
		if i < len(asked) {
			if symbol := str(object(asked[i])["symbol"]); symbol != "" {
				text += fmt.Sprintf(" (%q ×%d)", symbol, len(list(object(r)["words"])))
			}
		}
		ranges = append(ranges, text)
	}
	return "focused " + filename(result["file"]) + ": " + strings.Join(ranges, ", ")
}

// ErrorDetail describes the data of an error when it helps to correct the call.
func ErrorDetail(code string, data any) string {
	d := object(data)
	if code != "SYMBOL_NOT_FOUND" || d["index"] == nil {
		return ""
	}
	return fmt.Sprintf(" (range %d has %d matches)", integer(d["index"]), integer(d["found"]))
}

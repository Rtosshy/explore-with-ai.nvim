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
	return symbolPosition(result, "func ")
}

func symbolPosition(result map[string]any, prefix string) string {
	text := fmt.Sprintf("%s:%d", filename(result["file"]), integer(result["line"]))
	if symbol := str(result["symbol"]); symbol != "" {
		text += " (" + prefix + symbol + ")"
	}
	return text
}

// Where renders the result of get_location.
func Where(_, result map[string]any) string {
	text := position(result)
	if word := str(result["word"]); word != "" {
		text += fmt.Sprintf(" — cursor on %q", word)
	}
	view := "none"
	if v := object(result["view"]); v != nil {
		view = fmt.Sprintf("[%d] (depth %d, %d open)", integer(v["id"]), integer(v["depth"]), integer(v["expansions"]))
	}
	return text + fmt.Sprintf("\nfocus: %s / annotations: %d / step depth: %d / view: %s",
		focusSummary(result), integer(result["annotations"]), integer(result["depth"]), view)
}

func focusSummary(result map[string]any) string {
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
	return focus
}

// Read renders the result of read_range.
func Read(args, result map[string]any) string {
	return fmt.Sprintf("%s:%s of %d\n%s", filename(result["file"]), lineRange(result),
		integer(result["total"]), codeExcerpt(result, integer(args["end"])))
}

func numberedLines(result map[string]any) string {
	var lines []string
	for _, line := range list(result["lines"]) {
		lines = append(lines, str(line))
	}
	return Code(integer(result["start"]), lines)
}

func codeExcerpt(result map[string]any, end int) string {
	text := numberedLines(result)
	if next := integer(result["next"]); next > 0 {
		if end < next {
			end = next + 499
		}
		if total := integer(result["total"]); total >= next {
			end = min(end, total)
		}
		text += fmt.Sprintf("\ncut here: call nvim_read with start = %d and end = %d", next, min(end, next+499))
	}
	return text
}

// StepIn shows the destination and the definition around it.
func StepIn(_, result map[string]any) string {
	return fmt.Sprintf("→ %s, depth %d\n%s", symbolPosition(result, ""), integer(result["depth"]), codeExcerpt(result, 0))
}

// StepOut shows the restored location and focus.
func StepOut(_, result map[string]any) string {
	return fmt.Sprintf("← %s, depth %d\nfocus: %s", position(result), integer(result["depth"]), focusSummary(result))
}

func sourceLocations(value any) []string {
	var lines []string
	for _, item := range list(value) {
		loc := object(item)
		if loc == nil {
			continue
		}
		lines = append(lines, fmt.Sprintf("%s:%d: %s", filename(loc["file"]), integer(loc["line"]), strings.TrimSpace(str(loc["text"]))))
	}
	return lines
}

// References shows the total even when Neovim limits the list.
func References(_, result map[string]any) string {
	lines := sourceLocations(result["references"])
	total := integer(result["total"])
	header := fmt.Sprintf("%d references", total)
	if total == 1 {
		header = "1 reference"
	}
	if total > len(lines) {
		header += fmt.Sprintf(" (%d shown)", len(lines))
	}
	return strings.Join(append([]string{header}, lines...), "\n")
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
	if code == "AMBIGUOUS" {
		if lines := sourceLocations(d["candidates"]); len(lines) > 0 {
			return "\n" + strings.Join(lines, "\n")
		}
		return ""
	}
	if code != "SYMBOL_NOT_FOUND" || d["index"] == nil {
		return ""
	}
	return fmt.Sprintf(" (range %d has %d matches)", integer(d["index"]), integer(d["found"]))
}

func visibilityNote(result map[string]any) string {
	if hidden, _ := result["hidden"].(bool); hidden {
		return "\nThe user has hidden annotations. They are not visible. Do not ask the user to look at them."
	}
	return ""
}

func annotationPlacement(a map[string]any) string {
	placement := str(a["position"])
	if placement == "eol" {
		placement = "at the end of"
	}
	return placement + " " + position(a)
}

// Annotate renders the newly assigned ID and placement.
func Annotate(_, result map[string]any) string {
	return fmt.Sprintf("annotation %d added %s", integer(result["id"]), annotationPlacement(result)) + visibilityNote(result)
}

// AnnotationList keeps the order and original text supplied by Neovim.
func AnnotationList(_, result map[string]any) string {
	var entries []string
	for _, item := range list(result["annotations"]) {
		a := object(item)
		entries = append(entries, fmt.Sprintf("annotation %d %s: %s", integer(a["id"]), annotationPlacement(a), str(a["text"])))
	}
	if len(entries) == 0 {
		return "There are no annotations." + visibilityNote(result)
	}
	return strings.Join(entries, "\n") + visibilityNote(result)
}

// AnnotationUpdate confirms the ID from the request.
func AnnotationUpdate(args, result map[string]any) string {
	return fmt.Sprintf("annotation %d updated", integer(args["id"])) + visibilityNote(result)
}

// AnnotationRemove confirms the ID from the request.
func AnnotationRemove(args, _ map[string]any) string {
	return fmt.Sprintf("annotation %d removed", integer(args["id"]))
}

// Clear describes the requested scope, which defaults to both.
func Clear(args, _ map[string]any) string {
	switch str(args["scope"]) {
	case "focus":
		return "cleared focus"
	case "annotations":
		return "cleared annotations"
	default:
		return "cleared focus and annotations"
	}
}

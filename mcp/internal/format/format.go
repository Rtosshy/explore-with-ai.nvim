// Package format renders Neovim results as text for MCP clients.
package format

import (
	"fmt"
	"strconv"
	"strings"
)

// Code prefixes each source line with its aligned, one-based line number.
func Code(startLine int, lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	width := len(strconv.Itoa(startLine + len(lines) - 1))
	var out strings.Builder
	for i, line := range lines {
		if i > 0 {
			out.WriteByte('\n')
		}
		fmt.Fprintf(&out, "%*d│%s", width, startLine+i, line)
	}
	return out.String()
}

// Location describes a position and its optional enclosing function.
type Location struct {
	File   string `json:"file"`
	Line   int    `json:"line"`
	Symbol string `json:"symbol"`
}

func (loc Location) String() string {
	text := loc.File + ":" + strconv.Itoa(loc.Line)
	if loc.Symbol != "" {
		text += " func " + loc.Symbol
	}
	return text
}

// Error adds recovery advice when the error code suggests a next step.
func Error(code, message string) string {
	text := "[" + code + "] " + message
	switch code {
	case "NOT_CONNECTED":
		return text + "\nhint: check that Neovim is running with explore-with-ai.nvim loaded"
	case "PROTOCOL_MISMATCH":
		return text + "\nhint: use matching versions of the plugin and MCP server"
	case "WINDOW_FIXED":
		return text + "\nhint: ask the user to close that window or to unset 'winfixbuf' in it"
	case "INVALID_ARGS":
		return text + "\nhint: correct the argument named in the message and retry"
	case "AMBIGUOUS":
		return text + "\nhint: choose one candidate and use nvim_open with its file and line"
	case "NO_LSP":
		return text + "\nhint: the language server may still be starting. Retry shortly. If it remains unavailable, use nvim_read and nvim_open to navigate manually"
	case "NO_DEFINITION":
		return text + "\nhint: use nvim_read to inspect the code and nvim_open to navigate manually"
	case "LSP_TIMEOUT":
		return text + "\nhint: the language server may still be starting. Try again shortly."
	case "NO_VIEW":
		return text + "\nhint: use nvim_expand to open a view from a function call"
	case "VIEW_OPEN":
		return text + "\nhint: use nvim_close_view before retrying"
	case "VIEW_STALE":
		return text + "\nhint: use nvim_close_view and then nvim_expand to read the updated source"
	case "NOT_EXPANDABLE":
		return text + "\nhint: choose a function with a body or use nvim_step_in outside the view to inspect the definition"
	case "STACK_EMPTY":
		return text + "\nhint: there is nothing to return to. Use nvim_where to check your location."
	case "SYMBOL_NOT_FOUND":
		return text + "\nhint: use nvim_read to check the symbol and line range"
	default:
		return text
	}
}

// NextHint suggests an action after a successful tool call.
func NextHint(tool string) string {
	switch tool {
	case "nvim_where":
		return "next: in a view use nvim_view_rows, otherwise use nvim_focus or nvim_read"
	case "nvim_close_view":
		return "next: use nvim_focus to highlight lines or nvim_read to inspect the code"
	case "nvim_read":
		return "next: use nvim_open to show the file or nvim_focus to highlight lines in the reading window"
	case "nvim_open", "nvim_focus":
		return "next: use nvim_annotate to explain the code in 3 to 5 lines of plain text"
	case "nvim_annotate":
		return "next: use nvim_step_in or nvim_expand to follow a call, or nvim_references to see who calls a function"
	case "nvim_expand", "nvim_collapse":
		return "next: use nvim_view_rows to inspect the tree or nvim_close_view to return"
	case "nvim_view_rows":
		return "next: use nvim_expand to follow a call, nvim_collapse to fold a branch or nvim_close_view to return"
	case "nvim_step_in":
		return "next: use nvim_annotate to explain, nvim_step_in to go deeper or nvim_step_out to return"
	case "nvim_step_out":
		return "next: use nvim_focus to highlight more lines or nvim_step_in to follow another call"
	case "nvim_references":
		return "next: use nvim_open with a reference's file and line to show it"
	case "nvim_annotation_update":
		return "next: use nvim_annotation_list to review explanations or nvim_read to continue reading"
	case "nvim_annotation_list":
		return "next: use nvim_annotation_update or nvim_annotation_remove for outdated explanations"
	case "nvim_annotation_remove", "nvim_clear":
		return "next: use nvim_where to check the reading window"
	default:
		return ""
	}
}

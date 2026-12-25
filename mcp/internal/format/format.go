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
		return "next: use nvim_read to inspect the lines around the cursor"
	case "nvim_read":
		return "next: use nvim_open to show the file or nvim_focus to highlight lines in the reading window"
	case "nvim_open", "nvim_focus":
		return "next: use nvim_annotate to explain the code in 3 to 5 lines of plain text"
	case "nvim_annotate", "nvim_annotation_update":
		return "next: use nvim_annotation_list to review explanations or nvim_read to continue reading"
	case "nvim_annotation_list":
		return "next: use nvim_annotation_update or nvim_annotation_remove for outdated explanations"
	case "nvim_annotation_remove", "nvim_clear":
		return "next: use nvim_where to check the reading window"
	default:
		return ""
	}
}

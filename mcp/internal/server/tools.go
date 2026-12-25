package server

import (
	"encoding/json"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/format"
)

// tool maps one MCP tool to one method of the plugin's rpc.dispatch.
type tool struct {
	name        string
	title       string
	description string
	method      string
	readOnly    bool
	schema      json.RawMessage
	format      func(args, result map[string]any) string
}

// Adding a tool means adding an entry here. Keep the instructions in step.
var tools = []tool{
	{
		name:  "nvim_where",
		title: "Where the user is looking",
		description: "Report the file, line and function shown in the user's Neovim, " +
			"the word under the cursor, and which lines are highlighted now.",
		method:   "get_location",
		readOnly: true,
		schema:   json.RawMessage(`{"type": "object", "properties": {}, "additionalProperties": false}`),
		format:   format.Where,
	},
	{
		name:  "nvim_read",
		title: "Read lines",
		description: "Read lines of a file, including unsaved changes, without changing what the user sees. " +
			"Returns at most 500 lines per call.",
		method:   "read_range",
		readOnly: true,
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"file": {"type": "string", "minLength": 1, "description": "Absolute, or relative to Neovim's working directory. Defaults to the file on screen."},
				"start": {"type": "integer", "minimum": 1, "description": "First line, 1-based."},
				"end": {"type": "integer", "minimum": 1, "description": "Last line, inclusive. May be past the end of the file."}
			},
			"required": ["start", "end"],
			"additionalProperties": false
		}`),
		format: format.Read,
	},
	{
		name:  "nvim_open",
		title: "Open a file",
		description: "Show a file in the user's Neovim. With a line, move the cursor there and highlight it. " +
			"Replaces the previous highlight.",
		method: "open",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"file": {"type": "string", "minLength": 1, "description": "Absolute, or relative to Neovim's working directory."},
				"line": {"type": "integer", "minimum": 1, "description": "Line to show, 1-based."}
			},
			"required": ["file"],
			"additionalProperties": false
		}`),
		format: format.Open,
	},
	{
		name:  "nvim_focus",
		title: "Highlight lines",
		description: "Highlight one or more line ranges of the file on screen, and scroll to the first one if it is not visible. " +
			"Replaces the previous highlight.",
		method: "focus",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"ranges": {
					"type": "array",
					"minItems": 1,
					"description": "Put the range the user should look at first.",
					"items": {
						"type": "object",
						"properties": {
							"start": {"type": "integer", "minimum": 1, "description": "First line, 1-based."},
							"end": {"type": "integer", "minimum": 1, "description": "Last line, inclusive. Defaults to start."},
							"symbol": {"type": "string", "minLength": 1, "description": "Name to emphasize inside the range."},
							"occurrence": {"type": "integer", "minimum": 1, "description": "Emphasize only the n-th match of symbol in the range, 1-based. Defaults to all."}
						},
						"required": ["start"],
						"additionalProperties": false
					}
				}
			},
			"required": ["ranges"],
			"additionalProperties": false
		}`),
		format: format.Focus,
	},
}

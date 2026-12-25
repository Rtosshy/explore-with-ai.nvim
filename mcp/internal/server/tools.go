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
		title: "Current place in the reading window",
		description: "Report the file, line, function and word at the cursor of the reading window, the highlighted lines and any active expansion. " +
			"The reading window is the one these tools control: chosen on the first call, and kept until it is closed.",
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
				"file": {"type": "string", "minLength": 1, "description": "Absolute, or relative to Neovim's working directory. Defaults to the file in the reading window."},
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
		description: "Show a file in the reading window. With a line, move the cursor there and highlight it instead of the previous highlight. " +
			"With a symbol, place the cursor on the first matching definition or word and highlight its line. " +
			"Search only the specified line, or the whole file if line is omitted. With neither argument, clear the highlight.",
		method: "open",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"file": {"type": "string", "minLength": 1, "description": "Absolute, or relative to Neovim's working directory."},
				"line": {"type": "integer", "minimum": 1, "description": "Line to show, 1-based."},
				"symbol": {"type": "string", "minLength": 1, "description": "Definition or word to put the cursor on."}
			},
			"required": ["file"],
			"additionalProperties": false
		}`),
		format: format.Open,
	},
	{
		name:  "nvim_focus",
		title: "Highlight lines",
		description: "Highlight one or more line ranges of the file in the reading window, and scroll to the first one if it is not visible. " +
			"Replaces the previous highlight.",
		method: "focus",
		schema: json.RawMessage(focusSchema),
		format: format.Focus,
	},
	{
		name:        "nvim_annotate",
		title:       "Explain a line",
		description: "Add a short plain-text explanation in the reading window. Optionally highlight ranges in the same call.",
		method:      "annotate",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"line": {"type": "integer", "minimum": 1, "description": "Line to explain, 1-based."},
				"text": ` + annotationTextSchema + `,
				"position": {"type": "string", "enum": ["above", "below", "eol"], "description": "Defaults to above. Use eol for one short line of text."},
				"focus": ` + focusSchema + `
			},
			"required": ["line", "text"],
			"additionalProperties": false
		}`),
		format: format.Annotate,
	},
	{
		name:        "nvim_annotation_update",
		title:       "Update an annotation",
		description: "Replace the text of an annotation by ID without moving it.",
		method:      "update_annotation",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"id": {"type": "integer", "minimum": 1},
				"text": ` + annotationTextSchema + `
			},
			"required": ["id", "text"],
			"additionalProperties": false
		}`),
		format: format.AnnotationUpdate,
	},
	{
		name:        "nvim_annotation_remove",
		title:       "Remove an annotation",
		description: "Remove one annotation by ID.",
		method:      "remove_annotation",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {"id": {"type": "integer", "minimum": 1}},
			"required": ["id"],
			"additionalProperties": false
		}`),
		format: format.AnnotationRemove,
	},
	{
		name:        "nvim_annotation_list",
		title:       "List annotations",
		description: "List annotations across buffers with their IDs, current locations and text, including hidden annotations.",
		method:      "list_annotations",
		readOnly:    true,
		schema:      json.RawMessage(`{"type": "object", "properties": {}, "additionalProperties": false}`),
		format:      format.AnnotationList,
	},
	{
		name:        "nvim_step_in",
		title:       "Step into a definition",
		description: "Jump to a symbol's definition with the language server, highlight it and return up to 500 lines of code. Use nvim_step_out to return.",
		method:      "step_in",
		schema:      json.RawMessage(symbolSchema),
		format:      format.StepIn,
	},
	{
		name:        "nvim_step_out",
		title:       "Return to the caller",
		description: "Return to the location and highlight saved by the last nvim_step_in.",
		method:      "step_out",
		schema:      json.RawMessage(`{"type": "object", "properties": {}, "additionalProperties": false}`),
		format:      format.StepOut,
	},
	{
		name:        "nvim_references",
		title:       "Find references",
		description: "Find up to 100 references to a symbol, excluding its declaration, without moving the cursor. Use this to see who calls a function.",
		method:      "references",
		readOnly:    true,
		schema:      json.RawMessage(symbolSchema),
		format:      format.References,
	},
	{
		name:        "nvim_expand",
		title:       "Expand a call in place",
		description: "Show the callee's body below the call, opening a view of the current function if needed. Set recursive to also expand nested calls. Set lines to expand only part of a long body. Returns up to 500 lines.",
		method:      "expand",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {
				"symbol": {"type": "string", "minLength": 1, "description": "Name of the function to expand."},
				"line": {"type": "integer", "minimum": 1, "description": "Original source line, 1-based. Omit to search the view, or initially the focus or enclosing function."},
				"occurrence": {"type": "integer", "minimum": 1, "description": "Which match to expand, counting from 1. Defaults to 1."},
				"id": {"type": "integer", "minimum": 0, "description": "Search only this expansion, excluding nested expansions. Use 0 for the original code."},
				"layout": {"type": "string", "enum": ["replace", "split"], "description": "How to display the view: replace the window (default) or open a vertical split."},
				"recursive": {"type": "boolean", "description": "Also expand calls inside the expanded body. Defaults to false."},
				"scope": {"type": "string", "enum": ["project", "all"], "description": "Which nested calls recursive expansion follows: project files only, or all definitions. Defaults to project."},
				"max_depth": {"type": "integer", "minimum": 1, "description": "Maximum depth for recursive expansion. Defaults to 3."},
				"lines": {
					"type": "object",
					"description": "Expand only these lines of the callee's file, 1-based and inclusive. Omit to expand the whole body; bodies over 30 lines then show the first 30 and fold the rest.",
					"properties": {"start": {"type": "integer", "minimum": 1}, "end": {"type": "integer", "minimum": 1}},
					"required": ["start", "end"],
					"additionalProperties": false
				}
			},
			"required": ["symbol"],
			"additionalProperties": false
		}`),
		format: format.Expand,
	},
	{
		name:        "nvim_collapse",
		title:       "Collapse an expansion",
		description: "Remove an expansion and its descendants by ID, leaving the view open at the call.",
		method:      "collapse",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {"id": {"type": "integer", "minimum": 1}},
			"required": ["id"],
			"additionalProperties": false
		}`),
		format: format.Collapse,
	},
	{
		name:        "nvim_view_rows",
		title:       "Read the expanded view",
		description: "Read up to 500 rows in view order. Source line numbers can go backwards. Each extra │ marks one level of expansion.",
		method:      "view_rows",
		readOnly:    true,
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {"start": {"type": "integer", "minimum": 1, "description": "First view row, counting from 1. Defaults to 1."}},
			"additionalProperties": false
		}`),
		format: format.ViewRows,
	},
	{
		name:        "nvim_close_view",
		title:       "Close the expanded view",
		description: "Close the entire view and restore the original buffer, cursor and scroll position.",
		method:      "close_view",
		schema:      json.RawMessage(`{"type": "object", "properties": {}, "additionalProperties": false}`),
		format:      format.Where,
	},
	{
		name:        "nvim_clear",
		title:       "Clear focus or annotations",
		description: "Clear the highlight, all annotations, or both (default).",
		method:      "clear",
		schema: json.RawMessage(`{
			"type": "object",
			"properties": {"scope": {"type": "string", "enum": ["focus", "annotations", "all"]}},
			"additionalProperties": false
		}`),
		format: format.Clear,
	},
}

const annotationTextSchema = `{"type": "string", "pattern": "\\S", "description": "Plain text with optional line breaks. Aim for 3 to 5 lines."}`

const focusSchema = `{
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
}`

const symbolSchema = `{
	"type": "object",
	"properties": {
		"symbol": {"type": "string", "minLength": 1, "description": "Name to look up in the reading window."},
		"line": {"type": "integer", "minimum": 1, "description": "Search this line (1-based). Defaults to the focused ranges, or the cursor line without focus."},
		"occurrence": {"type": "integer", "minimum": 1, "description": "Which match to use across the searched lines, counting from 1. Defaults to 1."}
	},
	"required": ["symbol"],
	"additionalProperties": false
}`

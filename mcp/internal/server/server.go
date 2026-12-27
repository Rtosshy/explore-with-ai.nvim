// Package server builds the explore-with-ai MCP server.
//
// It translates each tool call into one call of the plugin. The server holds no
// state of its own: reading state lives inside Neovim (see docs/spec/README.md).
package server

import (
	"context"
	"errors"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/format"
	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimconn"
)

// Name is the MCP server name reported to clients.
const Name = "explore-with-ai"

// Version is the server version. It is overridden at build time with
// -ldflags "-X github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/server.Version=...".
var Version = "0.0.0-dev"

const instructions = `Read code together with the user in their running Neovim.

- These tools control one window, the reading window. It is the user's window at the first call and stays the same until it is closed.
- Start with nvim_where to locate the cursor, highlight lines with nvim_focus and explain them with nvim_annotate. You can include focus in the same call.
- Use nvim_step_in to read the callee on its own and nvim_step_out to return. Use nvim_expand to read it in the caller's flow. A long body is folded after 30 lines: read the rest with nvim_read, or pass lines to expand only the part you need.
- Inspect the expanded tree with nvim_view_rows, fold a branch with nvim_collapse or return to the original file with nvim_close_view.
- Use nvim_references to see who calls a function.
- Use nvim_read to inspect code without changing the screen or nvim_open to show a file in the reading window.
- Never edit files or write explanations as code comments. Use plain text without Markdown. Keep each annotation short, about 3 to 5 lines. Split longer explanations across several relevant places.
- A framed annotation shows "AI <id>" in its title. An eol note shows just the number after its text. The user may refer to either by number.
- Use position "eol" for a brief note beside the code (about 40 characters or fewer), and "above" or "below" for longer explanations.
- Use nvim_annotation_list to find IDs. Update outdated explanations with nvim_annotation_update or remove them with nvim_annotation_remove. Use nvim_clear to clear focus, annotations, or both.
- If the user has hidden annotations, they cannot see them. Do not ask the user to look at them.
- The user also moves the cursor and switches files there. When unsure, check with nvim_where. If the user asks about code it does not show, they may be in another window: ask which file they mean.
- Line numbers are 1-based.`

// Dispatcher calls a method of the plugin inside Neovim.
type Dispatcher interface {
	Dispatch(ctx context.Context, method string, params any) (any, error)
}

// New returns an MCP server whose tools call the plugin through d.
func New(d Dispatcher) *mcp.Server {
	s := mcp.NewServer(&mcp.Implementation{
		Name:    Name,
		Title:   "explore-with-ai.nvim",
		Version: Version,
	}, &mcp.ServerOptions{Instructions: instructions})
	no := false
	for _, t := range tools {
		// The SDK checks the arguments against the schema before the handler runs.
		mcp.AddTool(s, &mcp.Tool{
			Name:        t.name,
			Title:       t.title,
			Description: t.description,
			InputSchema: t.schema,
			Annotations: &mcp.ToolAnnotations{
				ReadOnlyHint:    t.readOnly,
				DestructiveHint: &no,
				OpenWorldHint:   &no,
			},
		}, handler(d, t))
	}
	return s
}

func handler(d Dispatcher, t tool) mcp.ToolHandlerFor[map[string]any, any] {
	return func(ctx context.Context, _ *mcp.CallToolRequest, args map[string]any) (*mcp.CallToolResult, any, error) {
		result, err := d.Dispatch(ctx, t.method, args)
		if err != nil {
			return &mcp.CallToolResult{IsError: true, Content: text(errorText(err))}, nil, nil
		}
		fields, _ := result.(map[string]any)
		// Claude Code would show structuredContent instead of the numbered lines and next-step hint.
		return &mcp.CallToolResult{
			Content: text(t.format(args, fields) + "\n" + format.NextHint(t.name)),
		}, nil, nil
	}
}

func text(s string) []mcp.Content {
	return []mcp.Content{&mcp.TextContent{Text: s}}
}

func errorText(err error) string {
	var e *nvimconn.Error
	if errors.As(err, &e) {
		return format.Error(e.Code, e.Message+format.ErrorDetail(e.Code, e.Data))
	}
	return format.Error("INTERNAL", err.Error())
}

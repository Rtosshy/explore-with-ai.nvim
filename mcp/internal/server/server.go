// Package server builds the read-with-ai MCP server.
//
// Tools are registered here in later steps. The server holds no state of its
// own: reading state lives inside Neovim (see docs/spec/README.md).
package server

import (
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Name is the MCP server name reported to clients.
const Name = "read-with-ai"

// Version is the server version. It is overridden at build time with
// -ldflags "-X github.com/Rtosshy/read-with-ai.nvim/mcp/internal/server.Version=...".
var Version = "0.0.0-dev"

// New returns an MCP server with no tools registered yet.
func New() *mcp.Server {
	return mcp.NewServer(&mcp.Implementation{
		Name:    Name,
		Title:   "read-with-ai.nvim",
		Version: Version,
	}, &mcp.ServerOptions{})
}

// Command explore-with-ai-mcp is the MCP server for explore-with-ai.nvim.
//
// It speaks MCP over stdio. stdout carries MCP messages only, so all logging
// goes to stderr.
package main

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimconn"
	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/server"
)

func main() {
	logger := slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: logLevel()}))
	slog.SetDefault(logger)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	slog.Info("starting", "name", server.Name, "version", server.Version)
	conn := nvimconn.New()
	err := server.New(conn).Run(ctx, &mcp.StdioTransport{})
	if closeErr := conn.Close(); closeErr != nil {
		slog.Debug("closing the Neovim connection", "error", closeErr)
	}
	if isNormalShutdown(err) {
		slog.Info("stopped")
		return
	}
	slog.Error("server stopped with error", "err", err)
	os.Exit(1)
}

// isNormalShutdown reports whether err means the client went away or we were
// asked to stop. The SDK's stdio transport returns an error (not nil) when
// stdin is closed, which is the normal way a client ends the server.
func isNormalShutdown(err error) bool {
	return err == nil ||
		errors.Is(err, io.EOF) ||
		errors.Is(err, mcp.ErrConnectionClosed) ||
		errors.Is(err, context.Canceled)
}

func logLevel() slog.Level {
	if os.Getenv("EXPLORE_WITH_AI_DEBUG") != "" {
		return slog.LevelDebug
	}
	return slog.LevelInfo
}

// Package nvimconn dispatches calls to a lazily selected Neovim.
package nvimconn

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"strings"
	"time"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/registry"
)

const protocol = 1

// Error describes an expected connection or plugin failure.
type Error struct {
	Code    string `msgpack:"code"`
	Message string `msgpack:"message"`
	Data    any    `msgpack:"data"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

func notConnected(message string) error {
	return &Error{Code: "NOT_CONNECTED", Message: message}
}

// Conn serializes calls to the same Neovim until it disconnects.
type Conn struct {
	gate             chan struct{}
	peer             *peer
	timeout          time.Duration
	candidateTimeout time.Duration
	dial             func(context.Context, string, string) (net.Conn, error)
}

// New defers socket discovery until the first call.
func New() *Conn {
	return &Conn{
		gate:             make(chan struct{}, 1),
		timeout:          10 * time.Second,
		candidateTimeout: 2 * time.Second,
		dial:             (&net.Dialer{}).DialContext,
	}
}

// Close releases the current connection. The next Dispatch connects again.
// Close waits for a running Dispatch. Cancel its context first to interrupt it.
func (c *Conn) Close() error {
	c.gate <- struct{}{}
	defer func() { <-c.gate }()
	return c.drop()
}

func (c *Conn) drop() error {
	if c.peer == nil {
		return nil
	}
	p := c.peer
	c.peer = nil
	return p.close()
}

// Dispatch shares one deadline across queueing, discovery, hello and any retry.
func (c *Conn) Dispatch(parent context.Context, method string, params any) (any, error) {
	ctx, cancel := context.WithTimeout(parent, c.timeout)
	defer cancel()
	select {
	case c.gate <- struct{}{}:
		defer func() { <-c.gate }()
	case <-ctx.Done():
		return nil, timeoutError(parent)
	}
	if ctx.Err() != nil {
		return nil, timeoutError(parent)
	}
	for attempt := 0; ; attempt++ {
		if c.peer == nil {
			p, err := c.connect(ctx)
			if err != nil {
				if ctx.Err() != nil {
					return nil, timeoutError(parent)
				}
				return nil, err
			}
			c.peer = p
		}
		result, err := c.peer.call(ctx, method, params)
		if ctx.Err() != nil {
			_ = c.drop()
			return nil, timeoutError(parent)
		}
		if isDecodeError(err) {
			_ = c.drop()
			return nil, err
		}
		if !broken(err) {
			return result, err
		}
		_ = c.drop()
		if attempt == 1 {
			return nil, notConnected(err.Error())
		}
	}
}

func timeoutError(parent context.Context) error {
	if err := parent.Err(); err != nil {
		return err
	}
	return notConnected("Neovim did not respond before the timeout")
}

func resolveSockets() ([]string, error) {
	if socket := os.Getenv("EXPLORE_WITH_AI_SOCKET"); socket != "" {
		return []string{socket}, nil
	}
	dir, err := registry.DefaultDir()
	if err != nil {
		return nil, fmt.Errorf("locating registry: %w", err)
	}
	cwd, err := os.Getwd()
	if err != nil {
		return nil, fmt.Errorf("getting working directory: %w", err)
	}
	entries, err := registry.Candidates(dir, cwd)
	if err != nil {
		return nil, fmt.Errorf("finding Neovim sockets: %w", err)
	}
	if len(entries) == 0 {
		return nil, errors.New("no registered Neovim for " + cwd)
	}
	sockets := make([]string, len(entries))
	for i, e := range entries {
		sockets[i] = e.Socket
	}
	return sockets, nil
}

func (c *Conn) connect(ctx context.Context) (*peer, error) {
	sockets, err := resolveSockets()
	if err != nil {
		return nil, notConnected(err.Error())
	}
	var reasons []string
	for i, socket := range sockets {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		p, version, err := c.handshake(ctx, socket, i < len(sockets)-1)
		if err == nil {
			if version == protocol {
				return p, nil
			}
			_ = p.close()
			return nil, &Error{
				Code:    "PROTOCOL_MISMATCH",
				Message: fmt.Sprintf("Neovim plugin uses protocol %d, MCP requires %d. Update the plugin or server.", version, protocol),
			}
		}
		reasons = append(reasons, fmt.Sprintf("%s: %v", socket, err))
	}
	return nil, notConnected(strings.Join(reasons, "; "))
}

// A suspended Neovim can accept a connection without answering hello.
func (c *Conn) handshake(ctx context.Context, socket string, more bool) (*peer, int64, error) {
	if more {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, c.candidateTimeout)
		defer cancel()
	}
	p, err := c.open(ctx, socket)
	if err != nil {
		return nil, 0, err
	}
	version, err := p.hello(ctx)
	if ctx.Err() != nil {
		err = fmt.Errorf("waiting for hello: %w", ctx.Err())
	}
	if err != nil {
		_ = p.close()
		return nil, 0, err
	}
	return p, version, nil
}

package nvimconn

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net"
	"strings"
	"syscall"
	"time"

	"github.com/neovim/go-client/msgpack"
	"github.com/neovim/go-client/msgpack/rpc"
)

const dispatchLua = "return require('explore_with_ai.rpc').dispatch(...)"

type peer struct {
	socket   net.Conn
	endpoint *rpc.Endpoint
	done     chan struct{}
	serveErr error
}

func socketNetwork(path string) string {
	if !strings.Contains(path, "/") {
		if _, _, err := net.SplitHostPort(path); err == nil {
			return "tcp"
		}
	}
	return "unix"
}

func (c *Conn) open(ctx context.Context, path string) (*peer, error) {
	socket, err := c.dial(ctx, socketNetwork(path), path)
	if err != nil {
		return nil, fmt.Errorf("dialing Neovim: %w", err)
	}
	// Keep RPC errors distinguishable from transport failures.
	endpoint, err := rpc.NewEndpoint(socket, socket, socket,
		rpc.WithLogf(func(format string, args ...any) { slog.Warn(fmt.Sprintf(format, args...)) }),
		rpc.WithExtensions(msgpack.ExtensionMap{0: decodeHandle, 1: decodeHandle, 2: decodeHandle}))
	if err != nil {
		_ = socket.Close()
		return nil, fmt.Errorf("creating RPC endpoint: %w", err)
	}
	p := &peer{socket: socket, endpoint: endpoint, done: make(chan struct{})}
	go func() {
		defer close(p.done)
		p.serveErr = endpoint.Serve()
		if err := p.serveErr; err != nil && !errors.Is(err, net.ErrClosed) {
			slog.Debug("Neovim RPC stopped", "error", err)
		}
	}()
	return p, nil
}

func (p *peer) close() error {
	err := p.endpoint.Close()
	<-p.done
	if err != nil && !errors.Is(err, net.ErrClosed) {
		return fmt.Errorf("closing Neovim RPC: %w", err)
	}
	return nil
}

func isDecodeError(err error) bool {
	var convert *msgpack.DecodeConvertError
	return errors.Is(err, rpc.ErrInternal) || errors.As(err, &convert)
}

func broken(err error) bool {
	var op *net.OpError
	return errors.Is(err, rpc.ErrClosed) || errors.Is(err, syscall.EPIPE) ||
		errors.Is(err, net.ErrClosed) || errors.Is(err, io.ErrClosedPipe) || errors.As(err, &op)
}

func lostConnection(err error) bool {
	return err == nil || errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) || broken(err)
}

func (p *peer) hello(ctx context.Context) (int64, error) {
	result, err := p.call(ctx, "hello", nil)
	if err != nil {
		return 0, fmt.Errorf("calling hello: %w", err)
	}
	info, _ := result.(map[string]any)
	switch version := info["protocol"].(type) {
	case int64:
		return version, nil
	case uint64:
		if version <= math.MaxInt64 {
			return int64(version), nil
		}
	}
	return 0, errors.New("hello returned no valid protocol version")
}

func (p *peer) call(ctx context.Context, method string, params any) (any, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if params == nil {
		params = map[string]any{}
	}
	var response struct {
		OK     bool  `msgpack:"ok"`
		Result any   `msgpack:"result"`
		Error  Error `msgpack:"error"`
	}
	// Closing the socket also interrupts a blocked write or a partial reply.
	stop := context.AfterFunc(ctx, func() { _ = p.socket.Close() })
	defer stop()
	args := []any{method, params}
	if deadline, ok := ctx.Deadline(); ok {
		args = append(args, max(0, time.Until(deadline).Milliseconds()))
	}
	if err := p.endpoint.Call("nvim_exec_lua", &response, dispatchLua, args); err != nil {
		if errors.Is(err, rpc.ErrInternal) || errors.Is(err, rpc.ErrClosed) {
			// Serve records the cause after waking pending calls.
			<-p.done
			if lostConnection(p.serveErr) {
				if p.serveErr != nil {
					return nil, fmt.Errorf("dispatching %s: %w: %v", method, rpc.ErrClosed, p.serveErr)
				}
				return nil, fmt.Errorf("dispatching %s: %w", method, rpc.ErrClosed)
			}
			return nil, fmt.Errorf("decoding %s reply: %w: %v", method, rpc.ErrInternal, p.serveErr)
		}
		return nil, fmt.Errorf("dispatching %s: %w", method, err)
	}
	if response.OK {
		return jsonValue(response.Result), nil
	}
	if response.Error.Code == "" {
		return nil, fmt.Errorf("invalid dispatch response for %s", method)
	}
	response.Error.Data = jsonValue(response.Error.Data)
	return nil, &response.Error
}

// Buffer, window and tabpage handles contain a MessagePack integer.
func decodeHandle(data []byte) (any, error) {
	var id int64
	if err := msgpack.NewDecoder(bytes.NewReader(data)).Decode(&id); err != nil {
		// EOF inside a complete extension is not a socket disconnect.
		return nil, fmt.Errorf("decoding Neovim handle: %v", err)
	}
	return id, nil
}

func jsonValue(value any) any {
	switch v := value.(type) {
	case map[string]any:
		for k, item := range v {
			v[k] = jsonValue(item)
		}
	case []any:
		for i, item := range v {
			v[i] = jsonValue(item)
		}
	case []byte:
		return string(v)
	case float64:
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return nil
		}
	}
	return value
}

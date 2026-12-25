package nvimconn

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"reflect"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/neovim/go-client/msgpack"
)

type step struct {
	noDeadline bool
	maxMS      int64
	method     string
	params     any
	result     any
	rpcError   any
	action     func(net.Conn)
}

func success(method string, result any) step {
	return step{method: method, result: map[string]any{"ok": true, "result": result}}
}

func hello(version int) step { return success("hello", map[string]any{"protocol": version}) }

func rawReply(method string, message any) step {
	return step{method: method, action: func(socket net.Conn) {
		_ = msgpack.NewEncoder(socket).Encode(message)
	}}
}

func disconnect(socket net.Conn) { _ = socket.Close() }
func hang(socket net.Conn)       { _, _ = io.Copy(io.Discard, socket) }

type fake struct {
	*Conn
	paths   []string
	network string
	calls   atomic.Int32
}

func scripted(t testing.TB, scripts ...[]step) *fake {
	t.Helper()
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "test")
	var wg sync.WaitGroup
	t.Cleanup(wg.Wait)
	f := &fake{Conn: newConn(t), network: "unix"}
	f.dial = func(_ context.Context, network, path string) (net.Conn, error) {
		if network != f.network {
			t.Errorf("network = %s", network)
		}
		i := len(f.paths)
		f.paths = append(f.paths, path)
		if i >= len(scripts) {
			t.Errorf("unexpected dial %s", path)
			return nil, errors.New("unexpected dial")
		}
		if scripts[i] == nil {
			return nil, errors.New("refused")
		}
		client, server := net.Pipe()
		wg.Go(func() {
			defer func() { _ = server.Close() }()
			dec, enc := msgpack.NewDecoder(server), msgpack.NewEncoder(server)
			for _, s := range scripts[i] {
				var req []any
				if err := dec.Decode(&req); err != nil {
					t.Errorf("reading %s: %v", s.method, err)
					return
				}
				if s.params == nil {
					s.params = map[string]any{}
				}
				params := []any{s.method, s.params}
				if !s.noDeadline {
					args := req[3].([]any)[1].([]any)
					if len(args) != 3 {
						t.Errorf("missing deadline in %v", args)
						return
					}
					limit := f.timeout.Milliseconds()
					if s.maxMS > 0 {
						limit = s.maxMS
					}
					checkRemaining(t, args[2], limit)
					params = append(params, args[2])
				}
				args := []any{"return require('explore_with_ai.rpc').dispatch(...)", params}
				if len(req) != 4 || fmt.Sprint(req[0]) != "0" || req[2] != "nvim_exec_lua" || !reflect.DeepEqual(req[3], args) {
					t.Errorf("request = %#v, want nvim_exec_lua %#v", req, args)
					return
				}
				if s.method != "hello" {
					f.calls.Add(1)
				}
				if s.action != nil {
					s.action(server)
					return
				}
				if err := enc.Encode([]any{1, req[1], s.rpcError, s.result}); err != nil {
					t.Errorf("writing %s: %v", s.method, err)
					return
				}
			}
			if n, _ := io.Copy(io.Discard, server); n != 0 {
				t.Errorf("unexpected request (%d bytes)", n)
			}
		})
		return client, nil
	}
	return f
}

func checkRemaining(t testing.TB, value any, limit int64) {
	t.Helper()
	var ms int64
	switch n := value.(type) {
	case int64:
		ms = n
	case uint64:
		ms = int64(n)
	default:
		t.Errorf("invalid remaining time %v", value)
		return
	}
	if ms <= 0 || ms > limit {
		t.Errorf("remaining time = %d ms, want 1..%d", ms, limit)
	}
}

func TestDispatchUsesShorterParentDeadline(t *testing.T) {
	call := success("step_in", true)
	call.maxMS = 1500
	f := scripted(t, []step{hello(1), call})
	ctx, cancel := context.WithTimeout(t.Context(), 1500*time.Millisecond)
	defer cancel()
	if _, err := f.Dispatch(ctx, "step_in", nil); err != nil {
		t.Fatal(err)
	}
}

func TestCallWithoutDeadline(t *testing.T) {
	call := success("references", true)
	call.noDeadline = true
	f := scripted(t, []step{call})
	p, err := f.open(context.Background(), "test")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = p.close() })
	if _, err := p.call(context.Background(), "references", nil); err != nil {
		t.Fatal(err)
	}
}

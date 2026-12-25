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

	"github.com/neovim/go-client/msgpack"
)

type step struct {
	method   string
	params   any
	result   any
	rpcError any
	action   func(net.Conn)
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
				args := []any{"return require('explore_with_ai.rpc').dispatch(...)", []any{s.method, s.params}}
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

package nvimconn

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/registry"
)

func newConn(t testing.TB) *Conn {
	t.Helper()
	c := New()
	t.Cleanup(func() { _ = c.Close() })
	return c
}

func dispatch(t testing.TB, c *Conn, method string) any {
	t.Helper()
	result, err := c.Dispatch(context.Background(), method, nil)
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func requireCode(t testing.TB, err error, code string) *Error {
	t.Helper()
	var e *Error
	if !errors.As(err, &e) || e.Code != code {
		t.Fatalf("want %s, got %v", code, err)
	}
	return e
}

func candidates(t testing.TB, paths ...string) {
	t.Helper()
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "")
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	dir, err := registry.DefaultDir()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for i, path := range paths {
		stamp := len(paths) - i
		entry := fmt.Sprintf(`{"socket":%q,"pid":%d,"cwd":"/","updated_at":%d}`, path, os.Getpid(), stamp)
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("%d.json", stamp)), []byte(entry), 0600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestStickyConnection(t *testing.T) {
	f := scripted(t, []step{hello(1), success("one", "ok"), success("two", "ok")})
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "first")
	dispatch(t, f.Conn, "one")
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "second")
	dispatch(t, f.Conn, "two")
	if !slices.Equal(f.paths, []string{"first"}) {
		t.Fatal(f.paths)
	}
}

func TestOverrideIsExclusive(t *testing.T) {
	f := scripted(t, nil)
	candidates(t, "other")
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "chosen")
	_, err := f.Dispatch(t.Context(), "test", nil)
	requireCode(t, err, "NOT_CONNECTED")
	if !slices.Equal(f.paths, []string{"chosen"}) {
		t.Fatal(f.paths)
	}
}

func TestFallback(t *testing.T) {
	f := scripted(t, nil, []step{{method: "hello", rpcError: "missing plugin"}}, []step{success("hello", "bad")}, []step{hello(1), success("test", true)})
	candidates(t, "dead", "missing", "invalid", "ok", "unused")
	dispatch(t, f.Conn, "test")
	if !slices.Equal(f.paths, []string{"dead", "missing", "invalid", "ok"}) {
		t.Fatal(f.paths)
	}
}

func TestReasons(t *testing.T) {
	f := scripted(t, nil, []step{{method: "hello", rpcError: "missing plugin"}})
	candidates(t, "dead", "wrong")
	_, err := f.Dispatch(t.Context(), "test", nil)
	e := requireCode(t, err, "NOT_CONNECTED")
	for _, part := range []string{"dead", "refused", "wrong", "missing plugin"} {
		if !strings.Contains(e.Message, part) {
			t.Fatal(e)
		}
	}
}

func TestMismatchStopsDiscovery(t *testing.T) {
	f := scripted(t, []step{hello(42)})
	candidates(t, "new", "old")
	_, err := f.Dispatch(t.Context(), "test", nil)
	e := requireCode(t, err, "PROTOCOL_MISMATCH")
	if !strings.Contains(e.Message, "42") || !strings.Contains(e.Message, "1") {
		t.Fatal(e)
	}
}

func TestRetryRediscovers(t *testing.T) {
	call := success("test", "ok")
	call.params = map[string]any{"file": "foo"}
	fail := call
	fail.action = func(socket net.Conn) {
		if err := os.Setenv("EXPLORE_WITH_AI_SOCKET", "other"); err != nil {
			t.Error(err)
		}
		disconnect(socket)
	}
	f := scripted(t, []step{hello(1), fail}, []step{hello(1), call})
	got, err := f.Dispatch(t.Context(), "test", call.params)
	if err != nil || got != "ok" || !slices.Equal(f.paths, []string{"test", "other"}) {
		t.Fatal(got, err, f.paths)
	}
}

func TestRetryOnlyOnce(t *testing.T) {
	script := []step{hello(1), {method: "test", action: disconnect}}
	f := scripted(t, script, script)
	_, err := f.Dispatch(t.Context(), "test", nil)
	requireCode(t, err, "NOT_CONNECTED")
	if len(f.paths) != 2 {
		t.Fatal(f.paths)
	}
}

func TestRPCErrorKeepsPeer(t *testing.T) {
	f := scripted(t, []step{hello(1), {method: "bad", rpcError: []any{0, "Lua error"}}, success("next", true)})
	_, err := f.Dispatch(t.Context(), "bad", nil)
	if err == nil || !strings.Contains(err.Error(), "Lua error") {
		t.Fatal(err)
	}
	dispatch(t, f.Conn, "next")
}

func TestPluginError(t *testing.T) {
	failure := map[string]any{"ok": false, "error": map[string]any{"code": "INVALID_ARGS", "message": "bad", "data": map[string]any{"key": "value"}}}
	f := scripted(t, []step{hello(1), {method: "bad", result: failure}})
	_, err := f.Dispatch(t.Context(), "bad", nil)
	e := requireCode(t, err, "INVALID_ARGS")
	if e.Message != "bad" || e.Data.(map[string]any)["key"] != "value" {
		t.Fatal(e)
	}
}

func TestTimeout(t *testing.T) {
	for _, method := range []string{"hello", "test"} {
		t.Run(method, func(t *testing.T) {
			script := []step{{method: method, action: hang}}
			if method != "hello" {
				script = append([]step{hello(1)}, script...)
			}
			f := scripted(t, script, []step{hello(1), success("next", true)})
			f.timeout = 100 * time.Millisecond
			_, err := f.Dispatch(t.Context(), "test", nil)
			e := requireCode(t, err, "NOT_CONNECTED")
			if !strings.Contains(e.Message, "did not respond") || len(f.paths) != 1 {
				t.Fatal(e, f.paths)
			}
			if f.peer != nil {
				t.Fatal("timed-out peer retained")
			}
			dispatch(t, f.Conn, "next")
		})
	}
}

func TestDialTimeout(t *testing.T) {
	c := newConn(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "test")
	c.timeout = 30 * time.Millisecond
	c.dial = func(ctx context.Context, _, _ string) (net.Conn, error) { <-ctx.Done(); return nil, ctx.Err() }
	_, err := c.Dispatch(t.Context(), "test", nil)
	requireCode(t, err, "NOT_CONNECTED")
}

func TestCancelInFlight(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	f := scripted(t, []step{hello(1), {method: "test", action: func(s net.Conn) { cancel(); hang(s) }}})
	_, err := f.Dispatch(ctx, "test", nil)
	if !errors.Is(err, context.Canceled) || f.peer != nil {
		t.Fatal(err)
	}
}

func TestQueueDeadline(t *testing.T) {
	c := newConn(t)
	c.gate <- struct{}{}
	defer func() { <-c.gate }()
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	_, err := c.Dispatch(ctx, "test", nil)
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
}

func TestJSONResult(t *testing.T) {
	f := scripted(t, []step{hello(1), success("test", map[string]any{"nested": []any{[]byte("text"), math.Inf(1), math.NaN()}})})
	data, err := json.Marshal(dispatch(t, f.Conn, "test"))
	if err != nil || string(data) != `{"nested":["text",null,null]}` {
		t.Fatal(string(data), err)
	}
}

func TestBlockedWrite(t *testing.T) {
	c := newConn(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "test")
	c.timeout = 50 * time.Millisecond
	c.dial = func(context.Context, string, string) (net.Conn, error) {
		client, server := net.Pipe()
		t.Cleanup(func() { _ = server.Close() })
		return client, nil
	}
	_, err := c.Dispatch(t.Context(), "test", nil)
	requireCode(t, err, "NOT_CONNECTED")
}

func TestPartialReply(t *testing.T) {
	f := scripted(t, []step{hello(1), {method: "test", action: func(socket net.Conn) {
		// Reply header and request ID, without the error or result.
		_, _ = socket.Write([]byte{0x94, 1, 2})
		hang(socket)
	}}})
	f.timeout = 100 * time.Millisecond
	_, err := f.Dispatch(t.Context(), "test", nil)
	requireCode(t, err, "NOT_CONNECTED")
}

func TestDecodeHandle(t *testing.T) {
	got, err := decodeHandle([]byte{0xcd, 1, 2})
	if err != nil || got != int64(258) {
		t.Fatal(got, err)
	}
}

func TestConcurrentCalls(t *testing.T) {
	script := []step{hello(1)}
	for range 10 {
		script = append(script, success("test", true))
	}
	f := scripted(t, script)
	done := make(chan error, 10)
	for range 10 {
		go func() { _, err := f.Dispatch(t.Context(), "test", nil); done <- err }()
	}
	for range 10 {
		if err := <-done; err != nil {
			t.Error(err)
		}
	}
	if len(f.paths) != 1 {
		t.Fatal(f.paths)
	}
}

func TestCloseAllowsNewConnection(t *testing.T) {
	script := []step{hello(1), success("test", true)}
	f := scripted(t, script, script)
	dispatch(t, f.Conn, "test")
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	dispatch(t, f.Conn, "test")
	if len(f.paths) != 2 {
		t.Fatal(f.paths)
	}
}

func TestSocketNetwork(t *testing.T) {
	for path, want := range map[string]string{
		"/tmp/nvim:1234": "unix", "dir/sock:1": "unix", "nvim.sock": "unix",
		"localhost:1234": "tcp", "127.0.0.1:61984": "tcp", "[::1]:1234": "tcp",
	} {
		if got := socketNetwork(path); got != want {
			t.Errorf("socketNetwork(%q) = %q, want %q", path, got, want)
		}
	}
}

func TestTCPDispatch(t *testing.T) {
	f := scripted(t, []step{hello(1), success("test", true)})
	f.network = "tcp"
	t.Setenv("EXPLORE_WITH_AI_SOCKET", "127.0.0.1:61984")
	dispatch(t, f.Conn, "test")
	if !slices.Equal(f.paths, []string{"127.0.0.1:61984"}) {
		t.Fatal(f.paths)
	}
}

func TestSuspendedCandidate(t *testing.T) {
	f := scripted(t, []step{{method: "hello", action: hang}}, []step{hello(1), success("test", true)})
	candidates(t, "suspended", "ready")
	f.candidateTimeout = 50 * time.Millisecond
	f.timeout = time.Second
	dispatch(t, f.Conn, "test")
	if !slices.Equal(f.paths, []string{"suspended", "ready"}) {
		t.Fatal(f.paths)
	}
}

func TestCandidateTimeoutReason(t *testing.T) {
	f := scripted(t, []step{{method: "hello", action: hang}}, nil)
	candidates(t, "suspended", "dead")
	f.candidateTimeout = 50 * time.Millisecond
	_, err := f.Dispatch(t.Context(), "test", nil)
	e := requireCode(t, err, "NOT_CONNECTED")
	if !strings.Contains(e.Message, "suspended: waiting for hello: context deadline exceeded") {
		t.Fatal(e)
	}
}

func TestCandidateDialDeadlines(t *testing.T) {
	for _, paths := range [][]string{{"only"}, {"first", "last"}} {
		t.Run(paths[0], func(t *testing.T) {
			candidates(t, paths...)
			c := newConn(t)
			c.candidateTimeout = 100 * time.Millisecond
			c.dial = func(ctx context.Context, _, path string) (net.Conn, error) {
				deadline, ok := ctx.Deadline()
				if !ok || (time.Until(deadline) < time.Second) != (path == "first") {
					t.Errorf("%s deadline = %v", path, deadline)
				}
				return nil, errors.New("refused")
			}
			_, err := c.Dispatch(t.Context(), "test", nil)
			requireCode(t, err, "NOT_CONNECTED")
		})
	}
}

func TestDecodeFailureDoesNotRetry(t *testing.T) {
	for name, bad := range map[string]step{
		"integer map key":        success("test", map[int]string{1: "a", 3: "b"}),
		"malformed request id":   rawReply("test", []any{1, "2", nil, true}),
		"malformed array length": rawReply("test", []any{1, 2, nil}),
		"invalid handle": {method: "test", action: func(socket net.Conn) {
			// Complete result with a one-byte handle missing its uint16 payload.
			_, _ = socket.Write([]byte("\x94\x01\x02\xc0\x81\xa6result\xd4\x00\xcd"))
		}},
	} {
		t.Run(name, func(t *testing.T) {
			f := scripted(t, []step{hello(1), bad}, []step{hello(1), success("test", true)})
			_, err := f.Dispatch(t.Context(), "test", nil)
			var e *Error
			if err == nil || errors.As(err, &e) || !strings.Contains(err.Error(), "test") {
				t.Fatalf("decode error = %v", err)
			}
			if f.calls.Load() != 1 || len(f.paths) != 1 || f.peer != nil {
				t.Fatalf("calls = %d, paths = %v, peer = %p", f.calls.Load(), f.paths, f.peer)
			}
		})
	}
}

func TestCutReplyRetriesOnce(t *testing.T) {
	for name, reply := range map[string]string{
		"before id": "\x94\x01",
		"header":    "\x94\x01\x02",
		"string":    "\x94\x01\x02\xc0\x81\xa6result\xa4ab",
	} {
		t.Run(name, func(t *testing.T) {
			cut := step{method: "test", action: func(socket net.Conn) { _, _ = socket.Write([]byte(reply)) }}
			f := scripted(t, []step{hello(1), cut}, []step{hello(1), success("test", "ok")})
			if got := dispatch(t, f.Conn, "test"); got != "ok" || f.calls.Load() != 2 {
				t.Fatal(got, f.calls.Load())
			}
		})
	}
}

type failAfterHello struct {
	net.Conn
	writes int
}

func (s *failAfterHello) Write(data []byte) (int, error) {
	s.writes++
	if s.writes > 1 {
		return 0, syscall.EPIPE
	}
	return s.Conn.Write(data)
}

func TestWriteFailureRetriesOnce(t *testing.T) {
	f := scripted(t, []step{hello(1)}, []step{hello(1), success("test", "ok")})
	dial := f.dial
	f.dial = func(ctx context.Context, network, path string) (net.Conn, error) {
		socket, err := dial(ctx, network, path)
		if err == nil && len(f.paths) == 1 {
			return &failAfterHello{Conn: socket}, nil
		}
		return socket, err
	}
	if got := dispatch(t, f.Conn, "test"); got != "ok" || len(f.paths) != 2 {
		t.Fatal(got, f.paths)
	}
}

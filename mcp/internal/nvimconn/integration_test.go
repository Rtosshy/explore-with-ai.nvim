//go:build integration

package nvimconn

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Rtosshy/explore-with-ai.nvim/mcp/internal/nvimtest"
)

func TestHello(t *testing.T) {
	instance := nvimtest.Start(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", instance.Socket)
	c := newConn(t)
	info := dispatch(t, c, "hello").(map[string]any)
	plugin, _ := info["plugin_version"].(string)
	nvim, _ := info["nvim_version"].(string)
	if plugin == "" || nvim == "" || (info["protocol"] != int64(1) && info["protocol"] != uint64(1)) {
		t.Fatalf("hello = %#v", info)
	}
}

func TestUnknownMethod(t *testing.T) {
	instance := nvimtest.Start(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", instance.Socket)
	_, err := newConn(t).Dispatch(context.Background(), "unknown", nil)
	if e := requireCode(t, err, "INVALID_ARGS"); !strings.Contains(e.Message, "unknown method") {
		t.Fatal(e)
	}
}

func TestReplaceNeovim(t *testing.T) {
	dir, err := os.MkdirTemp("", "ewai")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	path := filepath.Join(dir, "sock")
	t.Setenv("EXPLORE_WITH_AI_SOCKET", path)
	c := newConn(t)
	for _, name := range []string{"first", "second"} {
		if !t.Run(name, func(t *testing.T) {
			instance := nvimtest.Start(t)
			if err := instance.Nvim.Call("serverstart", nil, path); err != nil {
				t.Fatal(err)
			}
			if err := instance.Nvim.ExecLua("require('explore_with_ai').version = ...", nil, name); err != nil {
				t.Fatal(err)
			}
			if got := dispatch(t, c, "hello").(map[string]any)["plugin_version"]; got != name {
				t.Fatalf("version = %v", got)
			}
		}) {
			return
		}
		// The test helper kills Neovim, which can leave its socket behind.
		if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
	}
}

func TestSparseLuaTable(t *testing.T) {
	instance := nvimtest.Start(t)
	t.Setenv("EXPLORE_WITH_AI_SOCKET", instance.Socket)
	if err := instance.Nvim.ExecLua(`
 local rpc = require("explore_with_ai.rpc")
 local dispatch = rpc.dispatch
 rpc.dispatch = function(method, params)
   if method == "sparse" then
     return { ok = true, result = { [1] = "a", [3] = "b" } }
   end
   return dispatch(method, params)
 end`, nil); err != nil {
		t.Fatal(err)
	}
	result := dispatch(t, newConn(t), "sparse")
	data, err := json.Marshal(result)
	if err != nil || string(data) != `["a",null,"b"]` {
		t.Fatalf("result = %#v, JSON = %s, error = %v", result, data, err)
	}
}

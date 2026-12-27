-- Tests for lua/explore_with_ai/rpc.lua.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[rpc = require("explore_with_ai.rpc")]])
    end,
    post_once = child.stop,
  },
})

T["hello returns protocol and versions"] = function()
  local res = child.lua_get([[rpc.dispatch("hello")]])
  eq(res.ok, true)
  eq(res.result.protocol, 1)
  eq(res.result.plugin_version, child.lua_get([[require("explore_with_ai").version]]))
  eq(res.result.nvim_version, child.lua_get("tostring(vim.version())"))
end

T["unknown method returns an error instead of raising"] = function()
  local res = child.lua_get([[rpc.dispatch("no_such_method")]])
  eq(res.ok, false)
  eq(res.error.code, "INVALID_ARGS")
  eq(res.error.message, "unknown method: no_such_method")
end

T["vim.NIL params (msgpack nil over RPC) are treated as no params"] = function()
  local res = child.lua_get([[rpc.dispatch("hello", vim.NIL)]])
  eq(res.ok, true)
end

T["non-table params return an error instead of reaching the method"] = function()
  local res = child.lua_get([[rpc.dispatch("hello", "oops")]])
  eq(res.ok, false)
  eq(res.error.code, "INVALID_ARGS")
  eq(res.error.message, "params must be a table, got string")
end

local function invalid(method, params, arg)
  local response = child.lua_get(('rpc.dispatch("%s", %s)'):format(method, params))
  eq(response.ok, false)
  eq(response.error.code, "INVALID_ARGS")
  eq(response.error.data.arg, arg)
  eq(response.error.message:find(arg, 1, true), 1)
end

for _, case in ipairs({
  { "open", "{}", "file" },
  { "open", '{file="AGENTS.md",symbol=false}', "symbol" },
  { "step_in", "{}", "symbol" },
  { "step_in", '{symbol=""}', "symbol" },
  { "step_in", '{symbol="x",line=2}', "line" },
  { "step_in", '{symbol="x",occurrence=0}', "occurrence" },
  { "references", '{symbol="x",line=false}', "line" },
  { "references", '{symbol="x",occurrence=1.5}', "occurrence" },
  { "references", "{symbol=vim.NIL}", "symbol" },
  { "open", '{file=""}', "file" },
  { "open", '{file="AGENTS.md", line=1.5}', "line" },
  { "open", '{file="AGENTS.md", line=0}', "line" },
  { "read_range", '{start=1, ["end"]=2, file=false}', "file" },
  { "read_range", '{start=vim.NIL, ["end"]=1}', "start" },
  { "read_range", "{start=1}", "end" },
  { "read_range", '{start=2, ["end"]=1}', "end" },
  { "read_range", '{start=2, ["end"]=3}', "start" },
  { "focus", "{ranges=vim.NIL}", "ranges" },
  { "focus", "{ranges={}}", "ranges" },
  { "focus", "{ranges={start=1}}", "ranges" },
  { "focus", "{ranges={vim.NIL}}", "ranges[1]" },
  { "focus", "{ranges={{start=1},{start=2}}}", "ranges[2].start" },
  { "focus", "{ranges={{start=false}}}", "ranges[1].start" },
  { "focus", "{ranges={{start=0}}}", "ranges[1].start" },
  { "focus", '{ranges={{start=1,["end"]=2}}}', "ranges[1].end" },
  { "focus", '{ranges={{start=1,["end"]=false}}}', "ranges[1].end" },
  { "focus", '{ranges={{start=1,symbol=""}}}', "ranges[1].symbol" },
  { "focus", '{ranges={{start=1,symbol="a\\nb"}}}', "ranges[1].symbol" },
  { "focus", '{ranges={{start=1,symbol="a\\rb"}}}', "ranges[1].symbol" },
  { "focus", "{ranges={{start=1,symbol=1}}}", "ranges[1].symbol" },
  { "focus", "{ranges={{start=1,occurrence=1}}}", "ranges[1].occurrence" },
  { "focus", '{ranges={{start=1,symbol="a",occurrence=0}}}', "ranges[1].occurrence" },
  { "focus", '{ranges={{start=1,symbol="a",occurrence=1.5}}}', "ranges[1].occurrence" },
}) do
  T[case[1] .. " rejects " .. case[2]] = function()
    invalid(case[1], case[2], case[3])
  end
end

T["focus rejects a reversed range"] = function()
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, {"a", "b"})]])
  invalid("focus", '{ranges={{start=2,["end"]=1}}}', "ranges[1].end")
end

T["clear_focus encodes its result as an empty map"] = function()
  eq(child.lua_get([[vim.mpack.encode(rpc.dispatch("clear_focus").result):byte()]]), 0x80)
end

T["get_location is available without setup"] = function()
  eq(child.lua_get([[rpc.dispatch("get_location", vim.NIL).result.line]]), 1)
end

T["cursor expansion is not an RPC method"] = function()
  eq(child.lua_get([[rpc.dispatch("expand_at_cursor").error.data.arg]]), "method")
end

return T

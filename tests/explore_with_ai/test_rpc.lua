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

return T

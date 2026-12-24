-- Tests for lua/read_with_ai/init.lua. Each case runs in a fresh child
-- Neovim, so no state leaks between cases.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[M = require("read_with_ai")]])
    end,
    post_once = child.stop,
  },
})

T["version is a string"] = function()
  eq(child.lua_get("type(M.version)"), "string")
end

T["setup()"] = MiniTest.new_set()

T["setup()"]["works without options"] = function()
  child.lua("M.setup()")
  eq(child.lua_get("M.config"), {})
end

T["setup()"]["merges user options"] = function()
  child.lua("M.setup({ foo = { bar = 1 } })")
  eq(child.lua_get("M.config"), { foo = { bar = 1 } })
end

T["setup()"]["starts the registry"] = function()
  -- The child has no UI, and the registry skips Neovims without one.
  child.lua([[require("read_with_ai.core.registry")._has_ui = function() return true end]])
  child.lua("M.setup()")
  eq(child.lua_get([[vim.uv.fs_stat(require("read_with_ai.core.registry").path()) ~= nil]]), true)
end

return T

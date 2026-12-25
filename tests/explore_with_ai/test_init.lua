-- Tests for lua/explore_with_ai/init.lua. Each case runs in a fresh child
-- Neovim, so no state leaks between cases.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[M = require("explore_with_ai")]])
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
  eq(child.lua_get("M.config"), {
    lsp_timeout_ms = 5000,
    keymaps = { toggle_annotations = "<leader>ah", clear = "<leader>ac" },
    view = { exclude_dirs = { "vendor", "node_modules", ".git" }, fold_lines = 30 },
  })
end

T["setup()"]["merges user options"] = function()
  child.lua("M.setup({ foo = { bar = 1 } })")
  eq(child.lua_get("M.config.foo"), { bar = 1 })
end

T["setup()"]["starts the registry"] = function()
  -- The child has no UI, and the registry skips Neovims without one.
  child.lua("vim.api.nvim_list_uis = function() return { { width = 80 } } end")
  child.lua("M.setup()")
  eq(
    child.lua_get([[vim.uv.fs_stat(require("explore_with_ai.core.registry").path()) ~= nil]]),
    true
  )
end

T["setup()"]["defines the highlight groups"] = function()
  child.lua("M.setup()")
  eq(child.fn.hlexists("ExploreWithAiFocusLine"), 1)
  eq(child.fn.hlexists("ExploreWithAiFocusWord"), 1)
end

local line_bg = [[vim.api.nvim_get_hl(0, { name = "ExploreWithAiFocusLine", link = false }).bg]]

T["setup()"]["updates the line colour on a background change without a colorscheme"] = function()
  child.lua([[
    vim.g.colors_name = nil
    vim.o.background = "dark"
    M.setup()
  ]])
  local dark = child.lua_get(line_bg)
  child.o.background = "light"
  local light = child.lua_get(line_bg)
  eq(type(dark), "number")
  eq(type(light), "number")
  eq(light ~= dark, true)
end

T["setup()"]["keeps the user's line colour on a background change"] = function()
  child.lua([[
    vim.g.colors_name = nil
    vim.o.background = "dark"
    M.setup()
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#112233" })
  ]])
  child.o.background = "light"
  eq(child.lua_get(line_bg), 0x112233)
end

T["setup()"]["recomputes the highlight groups after :colorscheme"] = function()
  local word_bg = [[vim.api.nvim_get_hl(0, { name = "ExploreWithAiFocusWord" }).bg]]
  child.lua("M.setup()")
  local line_before, word_before = child.lua_get(line_bg), child.lua_get(word_bg)
  child.cmd("colorscheme morning")
  eq(type(child.lua_get(line_bg)), "number")
  eq(child.lua_get(line_bg) ~= line_before, true)
  eq(child.lua_get(word_bg), word_before)
end

return T

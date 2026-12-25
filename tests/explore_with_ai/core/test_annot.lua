---@diagnostic disable: invisible
local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        annot = require("explore_with_ai.core.annot")
        function rows(...)
          return vim.tbl_map(function(chunks)
            return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
          end, annot._virt_lines(...))
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["every row starts with the indent and the sign"] = function()
  eq(child.lua_get([[rows("one\n\ntwo", 80, 4)]]), { "    ▍ one", "    ▍ ", "    ▍ two" })
end

T["the text gets the width left by the indent and the sign"] = function()
  eq(child.lua_get([[rows(("x"):rep(25), 28, 2)]]), { "  ▍ " .. ("x"):rep(24), "  ▍ x" })
end

T["the indent shrinks to leave 20 cells for the text"] = function()
  eq(child.lua_get([[rows(("x"):rep(20), 25, 10)]]), { "   ▍ " .. ("x"):rep(20) })
end

T["a narrow window has no indent"] = function()
  eq(child.lua_get([[rows("abcdef", 5, 10)]]), { "▍ abc", "▍ def" })
end

T["a mark follows its line"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    mark = annot.track(0, 2)
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "new" })
  ]])
  eq(child.lua_get("annot.line(0, mark)"), 3)
end

T["a mark on deleted last lines stays inside the buffer"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    mark = annot.track(0, 3)
    vim.api.nvim_buf_set_lines(0, 1, -1, false, {})
  ]])
  eq(child.lua_get("annot.line(0, mark)"), 1)
end

T["an unknown mark has no line"] = function()
  eq(child.lua_get("annot.line(0, 99) == nil"), true)
end

T["the text colour depends on 'background'"] = function()
  local fg = [[vim.api.nvim_get_hl(0, { name = "ExploreWithAiAnnotation", link = false }).fg]]
  child.lua([[vim.o.background = "dark"; annot.define_highlights()]])
  local dark = child.lua_get(fg)
  child.lua([[vim.o.background = "light"; annot.define_highlights()]])
  eq(child.lua_get(fg) ~= dark, true)
end

return T

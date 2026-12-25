---@diagnostic disable: invisible
-- Tests for lua/read_with_ai/core/focus.lua.
--
-- Each internal step (focus._*) has its own unit tests, so a failure points at
-- one small function. apply() / clear() tests check only what they add on top
-- of those steps.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[focus = require("read_with_ai.core.focus")]])
    end,
    post_once = child.stop,
  },
})

T["_is_ident_byte()"] = MiniTest.new_set()

T["_is_ident_byte()"]["is false outside the string"] = function()
  eq(
    child.lua_get([[{ focus._is_ident_byte("ab", 0), focus._is_ident_byte("ab", 3) }]]),
    { false, false }
  )
end

T["_is_ident_byte()"]["is true for every byte of a multibyte character"] = function()
  -- "変" is 3 bytes in UTF-8, all of them 0x80 or above.
  eq(
    child.lua_get(
      [[vim.tbl_map(function(i) return focus._is_ident_byte("変", i) end, { 1, 2, 3 })]]
    ),
    { true, true, true }
  )
end

T["_is_ident_byte()"]["is true for ASCII letters, digits and underscore"] = function()
  eq(
    child.lua_get(
      [[vim.tbl_map(function(i) return focus._is_ident_byte("aZ0_", i) end, { 1, 2, 3, 4 })]]
    ),
    { true, true, true, true }
  )
end

T["_is_ident_byte()"]["is false for ASCII punctuation and spaces"] = function()
  eq(
    child.lua_get(
      [[vim.tbl_map(function(i) return focus._is_ident_byte(" .-(\t", i) end, { 1, 2, 3, 4, 5 })]]
    ),
    { false, false, false, false, false }
  )
end

T["_find_in_line()"] = MiniTest.new_set()

T["_find_in_line()"]["returns the byte columns of a literal match"] = function()
  -- Columns are 0-based, end exclusive, as nvim_buf_set_extmark takes them.
  eq(child.lua_get([[focus._find_in_line("  cfg := load()", "cfg")]]), { { 2, 5 } })
end

T["_find_in_line()"]["skips matches inside a longer identifier"] = function()
  eq(child.lua_get([[focus._find_in_line("error, err_x, err", "err")]]), { { 14, 17 } })
end

T["_find_in_line()"]["checks no boundary at an end that is punctuation"] = function()
  eq(child.lua_get([[focus._find_in_line("a->b", "->")]]), { { 1, 3 } })
end

T["_find_in_line()"]["finds nothing for an empty symbol"] = function()
  -- An empty symbol matches with zero length everywhere; searching on from the
  -- end of such a match never advances.
  eq(child.lua_get([[focus._find_in_line("abc", "")]]), {})
end

T["_find_symbol()"] = MiniTest.new_set()

T["_find_symbol()"]["returns every match in the range when occurrence is omitted"] = function()
  -- lines holds lines 10-12 of the buffer; matches carry 1-based line numbers.
  local got =
    child.lua_get([[focus._find_symbol({ "err := f()", "if err != nil {", "}" }, 10, "err")]])
  eq(got, { { 10, 0, 3 }, { 11, 3, 6 } })
end

T["_find_symbol()"]["returns only the n-th match for occurrence = n"] = function()
  local got =
    child.lua_get([[focus._find_symbol({ "err := f()", "if err != nil {", "}" }, 10, "err", 2)]])
  eq(got, { { 11, 3, 6 } })
end

T["_find_symbol()"]["returns nil and the count when occurrence exceeds the matches"] = function()
  -- A table with a nil hole does not cross RPC reliably, so compare in the child.
  local got = child.lua([[
    local matches, found = focus._find_symbol({ "err := f()", "if err != nil {", "}" }, 10, "err", 3)
    return { matches == nil, found }
  ]])
  eq(got, { true, 2 })
end

T["_find_symbol()"]["returns nil and 0 when the range has no match"] = function()
  local got = child.lua([[
    local matches, found = focus._find_symbol({ "x := f()" }, 10, "err")
    return { matches == nil, found }
  ]])
  eq(got, { true, 0 })
end

T["_merge_ranges()"] = MiniTest.new_set()

T["_merge_ranges()"]["sorts separate ranges top to bottom"] = function()
  eq(child.lua_get([[focus._merge_ranges({ { 20, 22 }, { 5, 5 } })]]), { { 5, 5 }, { 20, 22 } })
end

T["_merge_ranges()"]["merges overlapping ranges"] = function()
  eq(child.lua_get([[focus._merge_ranges({ { 10, 15 }, { 12, 20 } })]]), { { 10, 20 } })
end

T["_merge_ranges()"]["merges adjacent ranges"] = function()
  eq(child.lua_get([[focus._merge_ranges({ { 10, 12 }, { 13, 15 } })]]), { { 10, 15 } })
end

T["_merge_ranges()"]["keeps the end of a range that contains the next one"] = function()
  eq(child.lua_get([[focus._merge_ranges({ { 10, 20 }, { 12, 14 } })]]), { { 10, 20 } })
end

T["_merge_ranges()"]["leaves the caller's list as it was"] = function()
  -- The first range of the caller's list decides where the view goes.
  local got = child.lua([[
    local ranges = { { 20, 22 }, { 5, 21 } }
    focus._merge_ranges(ranges)
    return ranges
  ]])
  eq(got, { { 20, 22 }, { 5, 21 } })
end

-- Fills the current buffer with `n` lines ("line 1", "line 2", ...).
local function fill_buffer(n)
  child.lua(
    [[
    local lines = {}
    for i = 1, ... do lines[i] = "line " .. i end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  ]],
    { n }
  )
end

-- The focus extmarks of the current buffer as { start_row, start_col, end_row,
-- end_col, hl_group, hl_eol, priority }, rows and columns 0-based as extmarks
-- keep them.
local function focus_marks()
  return child.lua([[
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, focus.ns, 0, -1, { details = true })) do
      local d = m[4]
      out[#out + 1] = { m[2], m[3], d.end_row, d.end_col, d.hl_group, d.hl_eol or false, d.priority }
    end
    return out
  ]])
end

T["_draw_lines()"] = MiniTest.new_set()

T["_draw_lines()"]["puts one extmark with the line highlight on each range"] = function()
  -- hl_group with hl_eol, not line_hl_group: line_hl_group would cover the
  -- symbol highlight whatever its priority. The extmark ends at the start of
  -- the next line, so that hl_eol reaches the end of the range's last line.
  fill_buffer(30)
  child.lua([[focus._draw_lines(0, { { 5, 5 }, { 10, 20 } })]])
  eq(focus_marks(), {
    { 4, 0, 5, 0, "ReadWithAiFocusLine", true, 200 },
    { 9, 0, 20, 0, "ReadWithAiFocusLine", true, 200 },
  })
end

T["_draw_lines()"]["colours every line of a range on screen"] = function()
  -- One extmark with end_row must reach every line, not only the first.
  fill_buffer(10)
  child.lua([[
    vim.api.nvim_set_hl(0, "ReadWithAiFocusLine", { bg = "#334455" })
    focus._draw_lines(0, { { 2, 4 } })
  ]])
  -- The attribute of the first cell of screen rows 1-5 (buffer lines 1-5).
  local attr = child.get_screenshot().attr
  local first = vim.tbl_map(function(row)
    return attr[row][1]
  end, { 1, 2, 3, 4, 5 })
  eq(first[2] ~= first[1], true)
  eq({ first[3], first[4] }, { first[2], first[2] })
  eq(first[5], first[1])
end

T["_draw_lines()"]["colours a range that ends on the last line"] = function()
  -- The extmark would end at the start of the line after the last one, which
  -- the buffer does not have.
  fill_buffer(3)
  child.lua([[
    vim.api.nvim_set_hl(0, "ReadWithAiFocusLine", { bg = "#334455" })
    focus._draw_lines(0, { { 2, 3 } })
  ]])
  local attr = child.get_screenshot().attr
  -- Columns 1 and 20: the text, and past the end of the line.
  eq(attr[2][1] ~= attr[1][1], true)
  eq({ attr[2][20], attr[3][1], attr[3][20] }, { attr[2][1], attr[2][1], attr[2][1] })
end

T["_draw_lines()"]["colours an empty line inside a range"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "", "c", "d" })
    vim.api.nvim_set_hl(0, "ReadWithAiFocusLine", { bg = "#334455" })
    focus._draw_lines(0, { { 1, 3 } })
  ]])
  local attr = child.get_screenshot().attr
  eq(attr[4][1] ~= attr[1][1], true)
  eq(attr[2][1], attr[1][1])
end

T["_draw_words()"] = MiniTest.new_set()

T["_draw_words()"]["puts the symbol highlight on each match"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "err := f()", "if err != nil {" })
    focus._draw_words(0, { { 1, 0, 3 }, { 2, 3, 6 } })
  ]])
  eq(focus_marks(), {
    { 0, 0, 0, 3, "ReadWithAiFocusWord", false, 210 },
    { 1, 3, 1, 6, "ReadWithAiFocusWord", false, 210 },
  })
end

T["_draw_words()"]["shows the symbol above the line background on screen"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "if err != nil {" })
    vim.api.nvim_set_hl(0, "ReadWithAiFocusLine", { bg = "#334455" })
    vim.api.nvim_set_hl(0, "ReadWithAiFocusWord", { bg = "#ff8800" })
    focus._draw_lines(0, { { 1, 1 } })
    focus._draw_words(0, { { 1, 3, 6 } })
  ]])
  -- Screen columns are 1-based: "if " is 1-3, "err" is 4-6, " " is 7.
  local row = child.get_screenshot().attr[1]
  eq(row[4] ~= row[1], true)
  eq({ row[5], row[6] }, { row[4], row[4] })
  eq(row[7], row[1])
end

return T

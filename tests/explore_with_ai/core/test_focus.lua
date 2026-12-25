---@diagnostic disable: invisible
-- Tests for lua/explore_with_ai/core/focus.lua.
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
      child.lua([[focus = require("explore_with_ai.core.focus")]])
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

T["_find_in_line()"]["skips a Japanese identifier followed by another Japanese character"] = function()
  eq(child.lua_get([[focus._find_in_line("変数名", "変数")]]), {})
end

T["_find_in_line()"]["is case sensitive"] = function()
  eq(child.lua_get([[focus._find_in_line("Err", "err")]]), {})
end

T["_find_in_line()"]["returns every match on the line"] = function()
  eq(child.lua_get([[focus._find_in_line("x, x, x", "x")]]), { { 0, 1 }, { 3, 4 }, { 6, 7 } })
end

T["_find_in_line()"]["treats Lua pattern characters literally"] = function()
  eq(child.lua_get([[focus._find_in_line("axb a.b", "a.b")]]), { { 4, 7 } })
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
    { 4, 0, 5, 0, "ExploreWithAiFocusLine", true, 200 },
    { 9, 0, 20, 0, "ExploreWithAiFocusLine", true, 200 },
  })
end

T["_draw_lines()"]["colours every line of a range on screen"] = function()
  -- One extmark with end_row must reach every line, not only the first.
  fill_buffer(10)
  child.lua([[
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#334455" })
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
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#334455" })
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
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#334455" })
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
    { 0, 0, 0, 3, "ExploreWithAiFocusWord", false, 210 },
    { 1, 3, 1, 6, "ExploreWithAiFocusWord", false, 210 },
  })
end

T["_draw_words()"]["shows the symbol above the line background on screen"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "if err != nil {" })
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#334455" })
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusWord", { bg = "#ff8800" })
    focus._draw_lines(0, { { 1, 1 } })
    focus._draw_words(0, { { 1, 3, 6 } })
  ]])
  -- Screen columns are 1-based: "if " is 1-3, "err" is 4-6, " " is 7.
  local row = child.get_screenshot().attr[1]
  eq(row[4] ~= row[1], true)
  eq({ row[5], row[6] }, { row[4], row[4] })
  eq(row[7], row[1])
end

T["_line_bg()"] = MiniTest.new_set()

T["_line_bg()"]["is lighter than a dark background"] = function()
  eq(child.lua_get("focus._line_bg(0x000000)"), 0x1a1a1a)
end

T["_line_bg()"]["is darker than a light background"] = function()
  eq(child.lua_get("focus._line_bg(0xffffff)"), 0xe6e6e6)
end

T["_line_bg()"]["moves further when it would look like CursorLine"] = function()
  -- Exactly the first candidate, and one a few steps away from it.
  eq(child.lua_get("focus._line_bg(0x000000, 0x1a1a1a)"), 0x2e2e2e)
  eq(child.lua_get("focus._line_bg(0x000000, 0x1c1a18)"), 0x2e2e2e)
end

T["_line_bg()"]["ignores a CursorLine that differs in one channel"] = function()
  eq(child.lua_get("focus._line_bg(0x000000, 0x1a1a40)"), 0x1a1a1a)
end

T["define_highlights()"] = MiniTest.new_set()

local function get_hl(name, link)
  return child.api.nvim_get_hl(0, { name = name, link = link })
end

T["define_highlights()"]["computes the line background and copies CursorLine's cterm colours"] = function()
  child.lua([[
    vim.api.nvim_set_hl(0, "Normal", { bg = "#000000" })
    vim.api.nvim_set_hl(0, "CursorLine", { bg = "#1a1a1a", ctermbg = 236 })
    focus.define_highlights()
  ]])
  local hl = get_hl("ExploreWithAiFocusLine", false)
  eq({ hl.bg, hl.ctermbg }, { 0x2e2e2e, 236 })
end

T["define_highlights()"]["links to CursorLine when Normal has no background"] = function()
  child.lua([[
    vim.api.nvim_set_hl(0, "Normal", { fg = "#ffffff" })
    focus.define_highlights()
    vim.api.nvim_set_hl(0, "CursorLine", { bg = "#445566" })
  ]])
  eq(get_hl("ExploreWithAiFocusLine", false), get_hl("CursorLine", false))
end

T["define_highlights()"]["switches back to CursorLine when Normal loses its background"] = function()
  child.api.nvim_set_hl(0, "CursorLine", { bg = "#445566" })
  child.api.nvim_set_hl(0, "Normal", { fg = "#ffffff" })
  child.lua("focus.define_highlights()")
  eq(get_hl("ExploreWithAiFocusLineAuto", true).link, "CursorLine")

  child.api.nvim_set_hl(0, "Normal", { bg = "#000000" })
  child.lua("focus.define_highlights()")
  eq(get_hl("ExploreWithAiFocusLine", false).bg, 0x1a1a1a)

  child.api.nvim_set_hl(0, "Normal", { fg = "#ffffff" })
  child.lua("focus.define_highlights()")
  eq(get_hl("ExploreWithAiFocusLineAuto", true).link, "CursorLine")
end

T["define_highlights()"]["recomputes the line colour when Normal changes"] = function()
  child.lua([[
    vim.api.nvim_set_hl(0, "Normal", { bg = "#ffffff" })
    focus.define_highlights()
    vim.api.nvim_set_hl(0, "Normal", { bg = "#000000" })
    vim.api.nvim_set_hl(0, "CursorLine", { bg = "#333333" })
    focus.define_highlights()
  ]])
  eq(get_hl("ExploreWithAiFocusLine", false).bg, 0x1a1a1a)
end

T["define_highlights()"]["keeps a user override when Normal changes"] = function()
  child.lua([[
    focus.define_highlights()
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#112233" })
    vim.api.nvim_set_hl(0, "Normal", { bg = "#000000" })
    focus.define_highlights()
  ]])
  eq(get_hl("ExploreWithAiFocusLine", false).bg, 0x112233)
end

T["define_highlights()"]["gives the symbol GUI and cterm colours"] = function()
  child.lua("focus.define_highlights()")
  local hl = get_hl("ExploreWithAiFocusWord")
  eq({ hl.fg, hl.bg, hl.bold }, { 0x000000, 0xff9e3b, true })
  eq({ hl.ctermfg, hl.ctermbg, hl.cterm }, { 16, 215, { bold = true } })
end

T["define_highlights()"]["keeps the user's own colours"] = function()
  child.lua([[
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusLine", { bg = "#112233" })
    vim.api.nvim_set_hl(0, "ExploreWithAiFocusWord", { link = "Search" })
    focus.define_highlights()
  ]])
  eq(get_hl("ExploreWithAiFocusLine", false).bg, 0x112233)
  eq(get_hl("ExploreWithAiFocusWord").link, "Search")
end

T["clear()"] = MiniTest.new_set()

T["clear()"]["removes the highlights from every loaded buffer"] = function()
  local counts = child.lua([[
    local bufs = { vim.api.nvim_get_current_buf(), vim.api.nvim_create_buf(true, false) }
    for _, buf in ipairs(bufs) do
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "err" })
      focus._draw_lines(buf, { { 1, 1 } })
      focus._draw_words(buf, { { 1, 0, 3 } })
    end
    focus.clear()
    return vim.tbl_map(function(buf)
      return #vim.api.nvim_buf_get_extmarks(buf, focus.ns, 0, -1, {})
    end, bufs)
  ]])
  eq(counts, { 0, 0 })
end

T["clear()"]["leaves other namespaces alone"] = function()
  local count = child.lua([[
    local other = vim.api.nvim_create_namespace("other")
    vim.api.nvim_buf_set_extmark(0, other, 0, 0, {})
    focus.clear()
    return #vim.api.nvim_buf_get_extmarks(0, other, 0, -1, {})
  ]])
  eq(count, 1)
end

T["clear()"]["does not load unloaded buffers"] = function()
  local loaded = child.lua([[
    local buf = vim.fn.bufadd("never-loaded.txt")
    focus.clear()
    return vim.api.nvim_buf_is_loaded(buf)
  ]])
  eq(loaded, false)
end

T["_topline()"] = MiniTest.new_set()

-- _topline() with every line one row high.
local function topline(first, range_height, win_height)
  return child.lua(
    [[
    local first, range_height, win_height = ...
    return focus._topline(first, range_height, win_height, function(l) return first - l end)
  ]],
    { first, range_height, win_height }
  )
end

T["_topline()"]["centers a range that fits"] = function()
  eq(topline(50, 4, 20), 42)
end

T["_topline()"]["starts at the range when it fills the window or more"] = function()
  eq({ topline(50, 20, 20), topline(50, 21, 20), topline(50, 100, 20) }, { 50, 50, 50 })
end

T["_topline()"]["stops at the first line"] = function()
  eq(topline(3, 1, 20), 1)
end

T["_topline()"]["counts lines that take several rows"] = function()
  -- 3 rows per line above, 8 rows of room: two lines fit.
  eq(child.lua_get([[focus._topline(50, 4, 20, function(l) return (50 - l) * 3 end)]]), 48)
end

T["_topline()"]["steps over a closed fold in one call"] = function()
  eq(
    child.lua([[
    local calls = {}
    local top = focus._topline(10003, 4, 8, function(line)
      calls[#calls + 1] = line
      if line == 10002 then return 1, 2 end
      return 2
    end)
    return { top, calls }
  ]]),
    { 1, { 10002, 1 } }
  )
end

-- Attaches `n` virtual lines to line `lnum`.
local function add_virt_lines(lnum, n, above)
  child.lua(
    [[
    local lnum, n, above = ...
    local virt_lines = {}
    for i = 1, n do virt_lines[i] = { { "note" } } end
    vim.api.nvim_buf_set_extmark(0, vim.api.nvim_create_namespace("notes"), lnum - 1, 0,
      { virt_lines = virt_lines, virt_lines_above = above })
  ]],
    { lnum, n, above }
  )
end

T["_range_height()"] = MiniTest.new_set()

T["_range_height()"]["counts wrapped lines"] = function()
  child.o.columns = 80
  child.api.nvim_buf_set_lines(0, 0, -1, false, { ("x"):rep(200), "b" })
  eq(child.lua_get("focus._range_height(0, 1, 2)"), 4)
end

T["_range_height()"]["counts virtual lines above and below the range"] = function()
  fill_buffer(10)
  add_virt_lines(4, 2, true)
  add_virt_lines(5, 3, false)
  eq(child.lua_get("focus._range_height(0, 4, 5)"), 7)
end

T["_range_height()"]["counts virtual lines below the last line of the buffer"] = function()
  fill_buffer(10)
  add_virt_lines(10, 3, false)
  eq(child.lua_get("focus._range_height(0, 9, 10)"), 5)
end

T["_open_folds()"] = MiniTest.new_set()

T["_open_folds()"]["opens nested folds over the range and no others"] = function()
  fill_buffer(60)
  child.cmd("set foldmethod=manual")
  child.cmd("12,14fold | 10,20fold | 40,45fold")
  child.api.nvim_win_set_cursor(0, { 2, 3 })
  child.lua("focus._open_folds(13, 15)")
  eq({ child.fn.foldclosed(13), child.fn.foldclosed(15), child.fn.foldclosed(42) }, { -1, -1, 40 })
  eq(child.api.nvim_win_get_cursor(0), { 2, 3 })
end

T["_is_visible()"] = MiniTest.new_set()

T["_is_visible()"]["needs the whole range on screen"] = function()
  fill_buffer(100)
  child.api.nvim_win_set_cursor(0, { 30, 0 })
  child.fn.winrestview({ topline = 25 })
  local bottom = child.fn.line("w$")
  local function visible(first, last)
    return child.lua_get("focus._is_visible(...)", { first, last })
  end
  eq({ visible(25, bottom), visible(24, 26), visible(30, bottom + 1) }, { true, false, false })
end

T["_is_visible()"]["is false when the start of the top line is scrolled off"] = function()
  child.o.smoothscroll = true
  child.api.nvim_buf_set_lines(0, 0, -1, false, { ("x"):rep(400), "b", "c" })
  child.api.nvim_win_set_cursor(0, { 2, 0 })
  child.fn.winrestview({ topline = 1, skipcol = 80 })
  eq(child.fn.winsaveview().skipcol > 0, true)
  eq(child.lua_get("focus._is_visible(1, 2)"), false)
  eq(child.lua_get("focus._is_visible(2, 3)"), true)
end

T["_is_visible()"]["is false for a line taller than the window"] = function()
  child.api.nvim_buf_set_lines(0, 0, -1, false, { ("x"):rep(80 * 40) })
  eq(child.lua_get("focus._is_visible(1, 1)"), false)
end

T["_is_visible()"]["needs the virtual lines around the range on screen"] = function()
  fill_buffer(100)
  child.api.nvim_win_set_cursor(0, { 30, 0 })
  child.fn.winrestview({ topline = 25 })
  local bottom = child.fn.line("w$")
  add_virt_lines(bottom, 2, false)
  eq(child.lua_get("focus._is_visible(26, ...)", { bottom }), false)
  eq(child.lua_get("focus._is_visible(26, ...)", { bottom - 1 }), true)
  add_virt_lines(25, 2, true)
  child.fn.winrestview({ topline = 25, topfill = 0 })
  eq(child.lua_get("focus._is_visible(25, 26)"), false)
  child.fn.winrestview({ topline = 25, topfill = 2 })
  eq(child.lua_get("focus._is_visible(25, 26)"), true)
end

T["_first_nonblank()"] = MiniTest.new_set()

T["_first_nonblank()"]["is the first non-blank, or column 0 of a blank line"] = function()
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "\t  foo", "   ", "" })
  eq(
    child.lua_get("vim.tbl_map(focus._first_nonblank, { 1, 2, 3 })"),
    { { 1, 3 }, { 2, 0 }, { 3, 0 } }
  )
end

T["_show()"] = MiniTest.new_set()

-- { topline, cursor line, cursor col } after a redraw, which is when Neovim
-- would scroll back to a cursor left off screen.
local function view()
  child.cmd("redraw")
  local cursor = child.api.nvim_win_get_cursor(0)
  return { child.fn.line("w0"), cursor[1], cursor[2] }
end

T["_show()"]["moves nothing when the range is on screen"] = function()
  fill_buffer(100)
  child.api.nvim_win_set_cursor(0, { 3, 2 })
  child.lua("focus._show(0, 5, 8, { 6, 0, 4 })")
  eq(view(), { 1, 3, 2 })
end

T["_show()"]["centers a range that is off screen"] = function()
  fill_buffer(100)
  local height = child.api.nvim_win_get_height(0)
  child.lua("focus._show(0, 50, 53, { 51, 0, 4 })")
  eq(view(), { 50 - math.floor((height - 4) / 2), 51, 0 })
end

T["_show()"]["puts the start of a tall range at the top"] = function()
  fill_buffer(200)
  child.lua("focus._show(0, 50, 150, { 140, 0, 4 })")
  eq(view(), { 50, 50, 0 })
end

T["_show()"]["makes room for virtual lines"] = function()
  fill_buffer(100)
  add_virt_lines(50, 6, false)
  local height = child.api.nvim_win_get_height(0)
  child.lua("focus._show(0, 50, 51)")
  eq(view()[1], 50 - math.floor((height - 8) / 2))
end

T["_show()"]["scrolls a window that is not the current one"] = function()
  fill_buffer(100)
  child.lua([[
    target = vim.api.nvim_get_current_win()
    vim.cmd("split")
    current = vim.api.nvim_get_current_win()
    focus._show(target, 60, 60)
    vim.cmd("redraw")
  ]])
  eq(child.lua_get("vim.api.nvim_get_current_win() == current"), true)
  eq(child.lua_get("vim.fn.line('w0', current)"), 1)
  eq(child.lua_get("vim.fn.line('w0', target) > 40"), true)
end

-- The window height, without a winbar.
local function win_height()
  return child.fn.getwininfo(child.api.nvim_get_current_win())[1].height
end

T["_show()"]["puts the cursor on a symbol that 'scrolloff' leaves room for"] = function()
  fill_buffer(100)
  child.o.scrolloff = 2
  local last = 50 + win_height() - 3
  child.lua("local last = ...; focus._show(0, 50, last, { last, 0, 4 })", { last })
  local got = view()
  eq(got[2], last)
  eq(got[1] <= 50 and child.fn.line("w$") >= last, true)
end

T["_show()"]["uses the range start when 'scrolloff' rules out the symbol"] = function()
  fill_buffer(120)
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "  first" })
  child.api.nvim_win_set_cursor(0, { 100, 0 })
  child.o.scrolloff = 8
  -- At the top of the buffer the cursor needs no context above it.
  child.lua("local last = ...; focus._show(0, 1, last, { last, 0, 4 })", { win_height() })
  child.cmd("redraw")
  eq(child.api.nvim_win_get_cursor(0), { 1, 2 })
end

T["_show()"]["shows the whole range when the middle falls on a wrapped line"] = function()
  fill_buffer(120)
  child.o.columns = 80
  child.o.scrolloff = 8
  child.api.nvim_buf_set_lines(0, 56, 57, false, { ("x"):rep(300) })
  child.cmd("redraw")
  -- Line 57 occupies four rows, leaving three fewer buffer lines in the window.
  local last = 50 + win_height() - 1 - 3
  child.lua("focus._show(0, 50, ...)", { last })
  child.cmd("redraw")
  eq({ child.fn.line("w0"), child.fn.line("w$") }, { 50, last })
end

T["_show()"]["shows all of a range that fits whatever 'scrolloff' is"] = function()
  fill_buffer(200)
  local last = 50 + win_height() - 2
  for _, scrolloff in ipairs({ 5, 999 }) do
    child.o.scrolloff = scrolloff
    child.api.nvim_win_set_cursor(0, { 1, 0 })
    child.lua("focus._show(0, 50, ...)", { last })
    local got = view()
    eq(got[1] <= 50 and child.fn.line("w$") >= last, true)
    -- Showing it again finds it on screen and moves nothing.
    child.lua("focus._show(0, 50, ...)", { last })
    eq(view(), got)
  end
end

T["_show()"]["keeps the cursor on a symbol at the end of the buffer"] = function()
  fill_buffer(100)
  child.o.scrolloff = 8
  child.lua("focus._show(0, 91, 100, { 100, 0, 4 })")
  eq(view()[2], 100)
end

T["_show()"]["shows virtual lines above the range at the top of the window"] = function()
  fill_buffer(100)
  add_virt_lines(1, 3, true)
  child.api.nvim_win_set_cursor(0, { 90, 0 })
  child.lua("focus._show(0, 1, 3)")
  view()
  eq(child.fn.winsaveview().topfill, 3)

  -- A range that fills the window together with its virtual lines.
  local note = win_height() - 2
  add_virt_lines(50, note, true)
  child.lua("focus._show(0, 50, 51)")
  view()
  eq({ child.fn.line("w0"), child.fn.winsaveview().topfill }, { 50, note })
end

T["_show()"]["keeps the start of a line taller than the window"] = function()
  fill_buffer(100)
  child.o.smoothscroll = true
  child.api.nvim_buf_set_lines(0, 49, 50, false, { ("x"):rep(80 * 40) })
  child.lua("focus._show(0, 50, 50, { 50, 3000, 3004 })")
  eq(view(), { 50, 50, 0 })
  eq(child.fn.winsaveview().skipcol, 0)
end

T["_show()"]["scrolls when opening a fold pushes the range off screen"] = function()
  fill_buffer(100)
  child.cmd("set foldmethod=manual | 5,60fold")
  child.lua("focus._show(0, 55, 56)")
  local got = view()
  eq(got[2], 55)
  eq(got[1] <= 55 and child.fn.line("w$") >= 56, true)
end

T["_show()"]["counts a closed fold above the range as one row"] = function()
  fill_buffer(100)
  child.cmd("set foldmethod=manual | 20,48fold")
  child.api.nvim_win_set_cursor(0, { 100, 0 })
  child.lua("focus._show(0, 50, 50)")
  -- Above line 50: line 49, the fold, then lines 19, 18, ...
  eq(view()[1], 20 - (math.floor((win_height() - 1) / 2) - 2))
end

T["_show()"]["leaves the buffer and the window options alone"] = function()
  fill_buffer(100)
  child.bo.modified = false
  local state = [[{ vim.bo.modified, vim.fn.undotree().seq_last, vim.wo.scrolloff }]]
  local before = child.lua_get(state)
  child.lua("focus._show(0, 50, 53)")
  eq(child.lua_get(state), before)
end

T["_show()"]["shows all of a range whose virtual lines are on one side"] = function()
  -- The middle line by number is far from the middle of the window here.
  -- Skip { 50, 999 } because no cursor position shows the whole range.
  for _, pair in ipairs({ { 50, 8 }, { 58, 8 }, { 58, 999 } }) do
    local at, scrolloff = pair[1], pair[2]
    child.cmd("%bwipeout!")
    fill_buffer(100)
    child.o.scrolloff = scrolloff
    add_virt_lines(at, win_height() - 12, false)
    child.lua("focus._show(0, 50, 59)")
    view()
    eq({ at, scrolloff, child.lua_get("focus._is_visible(50, 59)") }, { at, scrolloff, true })
  end
end

T["_show()"]["moves off center when no cursor position works there"] = function()
  fill_buffer(100)
  child.o.scrolloff = 5
  -- Nine buffer lines and their notes leave one spare row.
  add_virt_lines(54, win_height() - 10, false)
  child.lua("focus._show(0, 50, 58)")
  child.cmd("redraw")
  eq(child.lua_get("focus._is_visible(50, 58)"), true)
end

-- Two spare rows put the center one line above the range. With the notes
-- after its first line, 'scrolljump' overshoots unless the range starts at the top.
local function prepare_lower_topline(first, spare)
  fill_buffer(first + 50)
  child.o.scrolloff = 3
  child.o.scrolljump = 10
  add_virt_lines(first, win_height() - 3 - (spare or 2), false)
  child.api.nvim_win_set_cursor(0, { 1, 0 })
end

T["_show()"]["finds a working topline below center"] = function()
  prepare_lower_topline(50)
  child.lua("focus._show(0, 50, 52)")
  eq(view(), { 50, 51, 0 })
  eq(child.lua_get("focus._is_visible(50, 52)"), true)
end

T["_show()"]["moves below a centered fold without opening it"] = function()
  prepare_lower_topline(10050)
  child.cmd("set foldmethod=manual | 50,10049fold")
  child.lua("focus._show(0, 10050, 10052)")
  eq(view(), { 10050, 10051, 0 })
  eq(child.lua_get("focus._is_visible(10050, 10052)"), true)
  eq(child.fn.foldclosed(10049), 50)
end

local function show_after_fold(size)
  child.cmd("enew! | set foldmethod=manual foldminlines=0 scrolloff=4 scrolljump=4")
  local first = 51 + size
  fill_buffer(first + 50)
  child.cmd(("50,%dfold"):format(first - 2))
  eq(child.fn.foldclosed(first - 2), 50)
  add_virt_lines(first, win_height() - 7, false)
  child.lua("local first = ...; focus._show(0, first, first + 2)", { first })
  return view()[1]
end

T["_show()"]["prefers one step below the centered fold to two above"] = function()
  eq(show_after_fold(10), 60)
end

T["_show()"]["keeps the same offset from the range for any fold size"] = function()
  for _, size in ipairs({ 1, 10, 1000 }) do
    eq(show_after_fold(size) - (51 + size), -1)
  end
end

local function search_trace(size, gap, spare)
  child.cmd("enew!")
  local first = 50 + size + gap
  prepare_lower_topline(first, spare)
  -- Force the search to exhaust both directions.
  if gap > 0 then
    child.o.scrolloff = 999
  end
  child.cmd(("set foldmethod=manual | 50,%dfold"):format(49 + size))
  return child.lua(
    [[
    local first = ...
    local height, restore = vim.api.nvim_win_text_height, vim.fn.winrestview
    local measurements, toplines = 0, {}
    vim.api.nvim_win_text_height = function(...)
      measurements = measurements + 1
      return height(...)
    end
    vim.fn.winrestview = function(view)
      toplines[#toplines + 1] = view.topline
      return restore(view)
    end
    focus._show(0, first, first + 2)
    vim.api.nvim_win_text_height, vim.fn.winrestview = height, restore
    return { measurements = measurements, toplines = toplines }
  ]],
    { first }
  )
end

local function search_counts(size, gap)
  local trace = search_trace(size, gap)
  eq(vim.tbl_contains(trace.toplines, 50), true)
  return { trace.measurements, #trace.toplines }
end

T["_show()"]["alternates above and below a centered fold"] = function()
  local tried = {}
  for _, top in ipairs(search_trace(10, 2, 6).toplines) do
    -- Each cursor position retries the same topline.
    if top ~= tried[#tried] then
      tried[#tried + 1] = top
    end
  end
  eq(tried, { 50, 49, 60, 48, 61, 47, 62, 50 })
end

T["_show()"]["skips the centered fold when searching down"] = function()
  eq(search_counts(10000, 0), search_counts(10, 0))
end

T["_show()"]["skips a fold when searching up"] = function()
  eq(search_counts(10000, 1), search_counts(10, 1))
end

T["_show()"]["shows all of a range exactly as tall as the window"] = function()
  fill_buffer(200)
  child.o.winbar = "winbar"
  child.cmd("redraw")
  local last = 50 + win_height() - 1
  for _, scrolloff in ipairs({ 0, 5, 999 }) do
    child.o.scrolloff = scrolloff
    child.api.nvim_win_set_cursor(0, { 1, 0 })
    child.lua("focus._show(0, 50, ...)", { last })
    view()
    eq({ scrolloff, child.fn.line("w0"), child.fn.line("w$") }, { scrolloff, 50, last })
  end
end

T["_show()"]["keeps the start of a line whose indent is taller than the window"] = function()
  fill_buffer(100)
  child.o.smoothscroll = true
  child.api.nvim_buf_set_lines(0, 49, 50, false, { ("\t"):rep(400) .. "x" })
  child.lua("focus._show(0, 50, 50)")
  eq(view(), { 50, 50, 0 })
  eq(child.fn.winsaveview().skipcol, 0)
end

T["_show()"]["only opens the fold when the range is then on screen"] = function()
  fill_buffer(100)
  child.cmd("set foldmethod=manual | 5,8fold")
  child.api.nvim_win_set_cursor(0, { 2, 3 })
  child.lua("focus._show(0, 6, 7)")
  eq(view(), { 1, 2, 3 })
  eq(child.fn.foldclosed(6), -1)
end

T["range_at()"] = MiniTest.new_set()

T["range_at()"]["clamps a deleted last range to the new EOF"] = function()
  fill_buffer(4)
  child.lua([[focus.apply(0, {{start=3,["end"]=4}})]])
  child.api.nvim_buf_set_lines(0, 2, -1, true, {})
  eq(child.lua_get("focus.range_at(0,1)"), { start = 2, ["end"] = 2 })
end

T["range_at()"]["expands only the range containing an insertion"] = function()
  fill_buffer(4)
  child.lua([[focus.apply(0, {{start=1,["end"]=3},{start=2}})]])
  child.api.nvim_buf_set_lines(0, 1, 1, true, { "inserted" })
  eq(child.lua_get("focus.range_at(0,1)"), { start = 1, ["end"] = 4 })
  eq(child.lua_get("focus.range_at(0,2)"), { start = 3, ["end"] = 3 })
end

T["range_at()"]["keeps a range when its first line is replaced"] = function()
  fill_buffer(5)
  child.lua([[focus.apply(0, {{start=2,["end"]=4}})]])
  child.api.nvim_buf_set_lines(0, 1, 2, true, { "new" })
  eq(child.lua_get("focus.range_at(0,1)"), { start = 2, ["end"] = 4 })
end

T["range_at()"]["redraws a replaced block in place"] = function()
  fill_buffer(5)
  child.lua([[focus.apply(0, {{start=2,["end"]=4}})]])
  child.api.nvim_buf_set_lines(0, 1, 4, true, { "a", "b", "c" })
  eq(focus_marks(), { { 1, 0, 4, 0, "ExploreWithAiFocusLine", true, 200 } })
end

T["range_at()"]["splits adjacent highlights around an insertion"] = function()
  fill_buffer(4)
  child.lua([[focus.apply(0, {{start=2},{start=3}})]])
  child.api.nvim_buf_set_lines(0, 2, 2, true, { "between" })
  eq(child.lua_get("focus.range_at(0,1)"), { start = 2, ["end"] = 2 })
  eq(child.lua_get("focus.range_at(0,2)"), { start = 4, ["end"] = 4 })
  eq(focus_marks(), {
    { 1, 0, 2, 0, "ExploreWithAiFocusLine", true, 200 },
    { 3, 0, 4, 0, "ExploreWithAiFocusLine", true, 200 },
  })
end

T["range_at()"]["redraws a deleted range on the next surviving line"] = function()
  fill_buffer(5)
  child.lua([[focus.apply(0, {{start=2,["end"]=4}})]])
  child.api.nvim_buf_set_lines(0, 1, 4, true, {})
  eq(focus_marks(), { { 1, 0, 2, 0, "ExploreWithAiFocusLine", true, 200 } })
end

T["range_at()"]["coalesces edits without moving the view"] = function()
  fill_buffer(100)
  child.lua([[
    focus.apply(0, {{start=2}})
    vim.api.nvim_win_set_cursor(0, {90, 1})
    vim.cmd.redraw()
    local draw = focus._draw_lines
    draws = 0
    focus._draw_lines = function(...)
      draws = draws + 1
      return draw(...)
    end
    vim.api.nvim_buf_set_lines(0, 1, 2, true, {"one"})
    vim.api.nvim_buf_set_lines(0, 1, 2, true, {"two"})
    before = vim.fn.winsaveview()
    immediate = draws
  ]])
  eq(child.lua_get("immediate"), 0)
  eq(child.lua_get("draws"), 1)
  eq(child.lua_get("vim.fn.winsaveview()"), child.lua_get("before"))
end

T["range_at()"]["reuses the attachment on repeated focus"] = function()
  fill_buffer(4)
  child.lua([[
    focus.apply(0, {{start=1}})
    focus.apply(0, {{start=2}})
    vim.api.nvim_buf_set_lines(0, 1, 1, true, {"above"})
  ]])
  eq(child.lua_get("focus.range_at(0,1)"), { start = 3, ["end"] = 3 })
end

T["range_at()"]["ignores queued redraws after moving focus"] = function()
  fill_buffer(4)
  child.lua([[
    old = vim.api.nvim_get_current_buf()
    focus.apply(0, {{start=2}})
    vim.api.nvim_buf_set_lines(old, 1, 1, true, {"above"})
    vim.cmd("hide enew")
    focus.apply(0, {{start=1}})
    vim.api.nvim_buf_set_lines(old, 0, 0, true, {"more"})
  ]])
  eq(child.lua_get("vim.api.nvim_buf_get_extmarks(old,focus.ns,0,-1,{})"), {})
  eq(child.lua_get("focus.range_at(0,1)"), { start = 1, ["end"] = 1 })
end

T["range_at()"]["forgets all anchors on clear"] = function()
  child.lua([[focus.apply(0, {{start=1}}); focus.clear()]])
  eq(child.lua_get("focus.range_at(0,1) == nil"), true)
end

T["apply()"] = MiniTest.new_set()

T["apply()"]["merges overlapping line highlights and draws each range's words"] = function()
  fill_buffer(8)
  child.lua([[
    focus.apply(0, {
      { start = 2, ["end"] = 4, symbol = "3" },
      { start = 4, ["end"] = 5, symbol = "5" },
      { start = 8 },
    })
  ]])
  eq(focus_marks(), {
    { 1, 0, 5, 0, "ExploreWithAiFocusLine", true, 200 },
    { 2, 5, 2, 6, "ExploreWithAiFocusWord", false, 210 },
    { 4, 5, 4, 6, "ExploreWithAiFocusWord", false, 210 },
    { 7, 0, 8, 0, "ExploreWithAiFocusLine", true, 200 },
  })
end

T["apply()"]["returns unmerged ranges and their words in the caller's order"] = function()
  fill_buffer(5)
  local result = child.lua([[
    return focus.apply(0, {
      { start = 4, ["end"] = 5, symbol = "line" },
      { start = 2, ["end"] = 4 },
      { start = 1, symbol = "1" },
    })
  ]])
  eq(result, {
    ranges = {
      { start = 4, ["end"] = 5, words = { { 4, 0, 4 }, { 5, 0, 4 } } },
      { start = 2, ["end"] = 4, words = {} },
      { start = 1, ["end"] = 1, words = { { 1, 5, 6 } } },
    },
  })
end

T["apply()"]["selects the requested occurrence"] = function()
  fill_buffer(5)
  local result = child.lua([[
    return focus.apply(0, { { start = 2, ["end"] = 5, symbol = "line", occurrence = 2 } })
  ]])
  eq(result.ranges[1].words, { { 3, 0, 4 } })
end

T["apply()"]["replaces the previous highlights"] = function()
  fill_buffer(5)
  child.lua([[
    focus.apply(0, { { start = 2, symbol = "2" } })
    focus.apply(0, { { start = 4 } })
  ]])
  eq(focus_marks(), { { 3, 0, 4, 0, "ExploreWithAiFocusLine", true, 200 } })
end

T["apply()"]["removes the previous highlights in another buffer"] = function()
  fill_buffer(5)
  local buf = child.api.nvim_get_current_buf()
  child.lua([[focus.apply(0, { { start = 2, symbol = "2" } })]])
  child.cmd("new")
  child.lua("focus.apply(0, { { start = 1 } })")
  eq(child.lua_get("vim.api.nvim_buf_get_extmarks(..., focus.ns, 0, -1, {})", { buf }), {})
end

local function check_miss(second, found)
  fill_buffer(100)
  child.cmd("set foldmethod=manual | 50,60fold")
  child.api.nvim_win_set_cursor(0, { 2, 3 })
  child.lua([[focus.apply(0, { { start = 3, symbol = "3" } })]])
  local marks, previous = focus_marks(), view()
  local got = child.lua(
    [[
    local result, miss = focus.apply(0, {
      { start = 55, symbol = "55" },
      ...,
      { start = 1, symbol = "missing" },
    })
    return { result == nil, miss }
  ]],
    { second }
  )
  eq(got, { true, { index = 2, symbol = second.symbol, found = found } })
  eq(focus_marks(), marks)
  eq(view(), previous)
  eq(child.fn.foldclosed(55), 50)
end

T["apply()"]["leaves the previous focus intact when the second symbol is missing"] = function()
  check_miss({ start = 2, symbol = "absent" }, 0)
end

T["apply()"]["leaves the previous focus intact when the occurrence is too large"] = function()
  check_miss({ start = 2, ["end"] = 3, symbol = "line", occurrence = 3 }, 2)
end

T["apply()"]["follows the first range and its first word even when another range is above"] = function()
  fill_buffer(100)
  child.api.nvim_buf_set_lines(0, 50, 51, false, { "if err then err" })
  child.lua([[
    focus.apply(0, { { start = 50, ["end"] = 52, symbol = "err" }, { start = 2 } })
  ]])
  local got = view()
  eq({ got[2], got[3] }, { 51, 3 })
  eq(got[1] <= 50 and child.fn.line("w$") >= 52, true)
end

T["apply()"]["leaves a fold over the second range closed"] = function()
  fill_buffer(100)
  child.cmd("set foldmethod=manual | 5,8fold")
  child.lua("focus.apply(0, { { start = 50 }, { start = 6 } })")
  eq(child.fn.foldclosed(6), 5)
end

T["apply()"]["targets another window's buffer without moving the current cursor"] = function()
  fill_buffer(100)
  local target = child.api.nvim_get_current_win()
  local buf = child.api.nvim_get_current_buf()
  child.cmd("new")
  local current = child.api.nvim_get_current_win()
  child.lua([[focus.apply(..., { { start = 60, symbol = "60" } })]], { target })
  eq(child.lua_get("#vim.api.nvim_buf_get_extmarks(..., focus.ns, 0, -1, {})", { buf }), 2)
  eq(child.api.nvim_win_get_cursor(target), { 60, 5 })
  eq(child.api.nvim_get_current_win(), current)
  eq(child.api.nvim_win_get_cursor(current), { 1, 0 })
  eq(focus_marks(), {})
end

T["apply()"]["defines both highlight groups without setup()"] = function()
  child.lua("focus.apply(0, { { start = 1 } })")
  eq(next(get_hl("ExploreWithAiFocusLine", false)) ~= nil, true)
  eq(next(get_hl("ExploreWithAiFocusWord")) ~= nil, true)
end

T["apply()"]["leaves the buffer unmodified and the undo history intact"] = function()
  fill_buffer(100)
  child.bo.modified = false
  local seq = child.fn.undotree().seq_last
  child.lua([[focus.apply(0, { { start = 50, symbol = "50" } })]])
  eq({ child.bo.modified, child.fn.undotree().seq_last }, { false, seq })
end

T["apply()"]["leaves the caller's ranges unchanged"] = function()
  fill_buffer(5)
  local ranges = { { start = 4, symbol = "4" }, { start = 2, ["end"] = 5 } }
  eq(child.lua("local ranges = ...; focus.apply(0, ranges); return ranges", { ranges }), ranges)
end

return T

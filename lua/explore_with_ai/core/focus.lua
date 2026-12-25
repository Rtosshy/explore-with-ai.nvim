--- Highlights the ranges the AI is talking about: a background on their lines,
--- and a stronger highlight on chosen symbols.
---@class explore_with_ai.core.focus
---@field ns integer the namespace of the visible highlights
local M = {}

M.ns = vim.api.nvim_create_namespace("explore_with_ai_focus")

local state = require("explore_with_ai.state")

-- Above treesitter's highlights (100); the symbol above the line background.
local PRIORITY_LINE = 200
local PRIORITY_WORD = 210

-- How far the line background moves from Normal's towards white or black: the
-- first ratio, or the second when the first lands on CursorLine's colour. They
-- are far enough apart that one colour cannot be close to both.
local LINE_BLENDS = { 0.10, 0.18 }
-- Two colours look the same when no channel differs by more than this.
local SAME_COLOUR = 4

--- Whether the byte at `i` of `s` belongs to an identifier: [%w_], or any byte
--- of a multibyte character. 'iskeyword' is not used, as it differs per buffer.
---@package
---@param s string
---@param i integer
---@return boolean
function M._is_ident_byte(s, i)
  local b = s:byte(i)
  return b ~= nil and (b >= 0x80 or s:sub(i, i):match("[%w_]") ~= nil)
end

--- Every occurrence of `symbol` in `text`, matched literally. Where `symbol`
--- starts (ends) with an identifier character, the byte before (after) the match
--- must not be one, so "err" does not match inside "error". An empty `symbol`
--- matches nothing.
---@package
---@param text string
---@param symbol string
---@return integer[][] matches { start_col, end_col } pairs, 0-based, end exclusive
function M._find_in_line(text, symbol)
  -- find() matches "" with zero length, and searching on from the end of such a
  -- match would never advance.
  if symbol == "" then
    return {}
  end
  local check_start = M._is_ident_byte(symbol, 1)
  local check_end = M._is_ident_byte(symbol, #symbol)
  local matches = {}
  local init = 1
  while true do
    local s, e = text:find(symbol, init, true)
    if s == nil then
      return matches
    end
    if
      (check_start and M._is_ident_byte(text, s - 1))
      or (check_end and M._is_ident_byte(text, e + 1))
    then
      init = s + 1
    else
      matches[#matches + 1] = { s - 1, e }
      init = e + 1
    end
  end
end

--- The matches of `symbol` in a range, top to bottom: all of them, or only the
--- `occurrence`-th. nil when there is nothing to highlight.
---@param lines string[] the lines of the range
---@param first integer the 1-based line number of lines[1]
---@param symbol string
---@param occurrence? integer
---@return integer[][]? matches { line, start_col, end_col }: line 1-based, columns as _find_in_line
---@return integer found how many matches the range holds
function M.find_symbol(lines, first, symbol, occurrence)
  local matches = {}
  for i, text in ipairs(lines) do
    for _, m in ipairs(M._find_in_line(text, symbol)) do
      matches[#matches + 1] = { first + i - 1, m[1], m[2] }
    end
  end
  local found = #matches
  if found == 0 or (occurrence ~= nil and occurrence > found) then
    return nil, found
  end
  if occurrence == nil then
    return matches, found
  end
  return { matches[occurrence] }, found
end

--- The line ranges to draw, top to bottom. The caller's list is not changed:
--- its first range still decides where the view goes.
---@package
---@param ranges integer[][] { start, end } pairs, 1-based, end inclusive, in any order
---@return integer[][] merged
function M._merge_ranges(ranges)
  local sorted = {}
  for i, r in ipairs(ranges) do
    sorted[i] = { r[1], r[2] }
  end
  table.sort(sorted, function(a, b)
    return a[1] < b[1]
  end)
  local merged = {}
  for _, r in ipairs(sorted) do
    local last = merged[#merged]
    -- Adjacent ranges merge too: they look the same and need one extmark less.
    if last ~= nil and r[1] <= last[2] + 1 then
      last[2] = math.max(last[2], r[2])
    else
      merged[#merged + 1] = r
    end
  end
  return merged
end

--- Puts the line background on each range: one extmark per range.
---
--- hl_group with hl_eol, not line_hl_group: a line_hl_group would cover the
--- symbol highlight whatever its priority. The extmark ends at the start of the
--- line after the range (0-based row r[2]), as hl_eol reaches past the end of a
--- line only when that end is inside the extmark.
---@package
---@param buf integer
---@param merged integer[][] { start, end } pairs, 1-based, end inclusive, not overlapping
---@return integer[] ids
function M._draw_lines(buf, merged)
  local ids = {}
  for i, r in ipairs(merged) do
    ids[i] = vim.api.nvim_buf_set_extmark(buf, M.ns, r[1] - 1, 0, {
      end_row = r[2],
      end_col = 0,
      hl_group = "ExploreWithAiFocusLine",
      hl_eol = true,
      priority = PRIORITY_LINE,
    })
  end
  return ids
end

--- Puts the symbol highlight on each match.
---@package
---@param buf integer
---@param words integer[][] { line, start_col, end_col } as find_symbol returns them
function M._draw_words(buf, words)
  for _, w in ipairs(words) do
    vim.api.nvim_buf_set_extmark(buf, M.ns, w[1] - 1, w[2], {
      end_col = w[3],
      hl_group = "ExploreWithAiFocusWord",
      priority = PRIORITY_WORD,
    })
  end
end

---@param colour integer 0xRRGGBB
---@return integer[] channels { r, g, b }
local function channels(colour)
  return { math.floor(colour / 0x10000), math.floor(colour / 0x100) % 0x100, colour % 0x100 }
end

---@param a integer[]
---@param b integer[]
---@return boolean
local function looks_same(a, b)
  for i = 1, 3 do
    if math.abs(a[i] - b[i]) > SAME_COLOUR then
      return false
    end
  end
  return true
end

--- The background for focused lines: a little lighter than a dark `normal`, a
--- little darker than a light one, and never the same as `cursorline`.
---@package
---@param normal integer Normal's background, 0xRRGGBB
---@param cursorline? integer CursorLine's background, if it has one
---@return integer colour 0xRRGGBB
function M._line_bg(normal, cursorline)
  local from = channels(normal)
  local luminance = 0.299 * from[1] + 0.587 * from[2] + 0.114 * from[3]
  local target = luminance < 128 and 255 or 0
  local blended
  for _, ratio in ipairs(LINE_BLENDS) do
    blended = vim.tbl_map(function(c)
      return math.floor(c + (target - c) * ratio + 0.5)
    end, from)
    if cursorline == nil or not looks_same(blended, channels(cursorline)) then
      break
    end
  end
  return blended[1] * 0x10000 + blended[2] * 0x100 + blended[3]
end

--- Recomputes the internal line colour each time. The public group links to
--- it by default so a user's own definition survives background changes.
---
--- Neovim may turn on 'termguicolors' after setup(). Each group carries both
--- GUI and cterm colours, so nothing needs redefining when that happens.
function M.define_highlights()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local line = { link = "CursorLine" }
  if normal.bg ~= nil then
    local cursorline = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
    line = {
      bg = M._line_bg(normal.bg, cursorline.bg),
      -- There is no way to compute a shade in the terminal's palette.
      ctermfg = cursorline.ctermfg,
      ctermbg = cursorline.ctermbg,
      cterm = cursorline.cterm,
    }
  end
  vim.api.nvim_set_hl(0, "ExploreWithAiFocusLineAuto", line)
  vim.api.nvim_set_hl(
    0,
    "ExploreWithAiFocusLine",
    { default = true, link = "ExploreWithAiFocusLineAuto" }
  )
  vim.api.nvim_set_hl(0, "ExploreWithAiFocusWord", {
    default = true,
    fg = "#000000",
    bg = "#ff9e3b",
    bold = true,
    ctermfg = 16,
    ctermbg = 215,
    cterm = { bold = true },
  })
end

--- Removes the focus highlights from every loaded buffer. Going through all of
--- them means nobody has to remember where the last focus was drawn.
function M.clear()
  state.current = nil
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    end
  end
end

--- The line to put at the top of the window so that a range is centered. A range
--- taller than the window starts at the top instead.
---@package
---@param first integer the first line of the range, 1-based
---@param range_height integer screen rows the range takes
---@param win_height integer screen rows of the window
---@param rows_above fun(lnum: integer): integer, integer? rows before `first` and optional fold start
---@return integer topline
function M._topline(first, range_height, win_height, rows_above)
  -- Negative when the range does not fit, so that no line goes above it.
  local room = math.floor((win_height - range_height) / 2)
  local top = first
  while top > 1 do
    local rows, fold_start = rows_above(top - 1)
    if rows > room then
      break
    end
    top = fold_start or top - 1
  end
  return top
end

--- Virtual lines shown right above line `lnum`: its own virt_lines_above and the
--- virt_lines of the line before, which Neovim counts as filler above `lnum`.
---@param win integer
---@param lnum integer 1-based
---@return integer
local function fill_above(win, lnum)
  return vim.api.nvim_win_text_height(win, { start_row = lnum - 1, end_row = lnum - 1 }).fill
end

--- Virtual lines shown right below line `lnum`.
---@param win integer
---@param lnum integer 1-based
---@return integer
local function fill_below(win, lnum)
  if lnum < vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)) then
    return fill_above(win, lnum + 1)
  end
  -- Those below the last line of the buffer count only without end_row.
  return vim.api.nvim_win_text_height(win, { start_row = lnum - 1 }).fill - fill_above(win, lnum)
end

--- Screen rows that lines `first` to `last` take, with wrapping, folds and the
--- virtual lines between them, but not those above `first` or below `last`.
---@param win integer
---@param first integer 1-based
---@param last integer 1-based, inclusive
---@param skipcol? integer cells of `first` scrolled off with 'smoothscroll'
---@return integer
local function text_rows(win, first, last, skipcol)
  return vim.api.nvim_win_text_height(win, {
    start_row = first - 1,
    start_vcol = skipcol or 0, -- when given, leaves out the filler above `first`
    end_row = last - 1,
  }).all
end

--- Screen rows a range takes, including the virtual lines right above and below
--- it: annotations of its first and last line are shown there.
---@package
---@param win integer
---@param first integer 1-based
---@param last integer 1-based, inclusive
---@return integer
function M._range_height(win, first, last)
  return fill_above(win, first) + text_rows(win, first, last) + fill_below(win, last)
end

--- Opens the closed folds that hide lines of a range, one level at a time, so
--- that no more is opened than needed. Works in the current window and does not
--- move the cursor, unlike zv.
---@package
---@param first integer 1-based
---@param last integer 1-based, inclusive
function M._open_folds(first, last)
  for lnum = first, last do
    while vim.fn.foldclosed(lnum) ~= -1 do
      vim.cmd(("%dfoldopen"):format(lnum))
    end
  end
end

--- The window height without the winbar, which nvim_win_get_height() counts.
---@param win integer a window ID, not 0: getwininfo() does not take it
---@return integer
local function text_area_height(win)
  return vim.fn.getwininfo(win)[1].height
end

--- Whether the start of line `lnum` is on screen or below it, not scrolled off
--- the top. Works in the current window.
---@param lnum integer 1-based
---@return boolean
local function start_not_above(lnum)
  -- Makes Neovim scroll to the cursor now rather than at the next redraw.
  -- line("w0") would do that for topline but not for skipcol.
  vim.fn.wincol()
  local view = vim.fn.winsaveview()
  return view.topline < lnum or (view.topline == lnum and view.skipcol == 0)
end

--- Whether a range is fully on screen in the current window, with the virtual
--- lines right above and below it.
---@package
---@param first integer 1-based
---@param last integer 1-based, inclusive
---@return boolean
function M._is_visible(first, last)
  if not start_not_above(first) then
    return false
  end
  local win = vim.api.nvim_get_current_win()
  local view = vim.fn.winsaveview()
  if view.topline == first and view.topfill < fill_above(win, first) then
    return false
  end
  -- Not line("w$"): it is the top line even when that is cut off at the bottom,
  -- and says nothing about virtual lines.
  local rows = view.topfill
    + text_rows(win, view.topline, last, view.skipcol)
    + fill_below(win, last)
  return rows <= text_area_height(win)
end

--- The first non-blank of a line of the current buffer, or its start.
---@package
---@param lnum integer 1-based
---@return integer[] cursor { line, col }: line 1-based, column 0-based
function M._first_nonblank(lnum)
  local text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, true)[1]
  return { lnum, (text:find("%S") or 1) - 1 }
end

-- The middle screen row may be virtual or partway through a wrapped line.
local function try_from_middle(win, first, last, range_height, try)
  local middle = first
  local fill = fill_above(win, first)
  while middle < last and fill + text_rows(win, first, middle) < range_height / 2 do
    middle = middle + 1
  end
  if try(M._first_nonblank(middle)) then
    return true
  end
  for offset = 1, math.max(middle - first, last - middle) do
    if middle - offset >= first and try(M._first_nonblank(middle - offset)) then
      return true
    end
    if middle + offset <= last and try(M._first_nonblank(middle + offset)) then
      return true
    end
  end
  return false
end

--- Brings a range into view in `win`. Neither the view nor the cursor moves when
--- all of it is on screen already.
---
--- Neovim scrolls to keep the cursor on screen and 'scrolloff' lines around it,
--- which can push part of the range out. Rather than predicting that, this tries
--- cursor positions in order of preference and keeps the first that leaves the
--- range (or, when it is too tall, its start) on screen. If a fitting range
--- cannot be shown centered, retry with toplines above and below center.
---@package
---@param win integer
---@param first integer 1-based
---@param last integer 1-based, inclusive
---@param word? integer[] the first highlighted symbol of the range, as find_symbol returns it
function M._show(win, first, last, word)
  vim.api.nvim_win_call(win, function()
    M._open_folds(first, last)
    if M._is_visible(first, last) then
      return
    end
    win = vim.api.nvim_get_current_win() -- in case it was 0
    local win_height = text_area_height(win)
    local range_height = M._range_height(win, first, last)
    local fits = range_height <= win_height
    local function rows_above(lnum)
      local fold_start = vim.fn.foldclosed(lnum)
      if fold_start ~= -1 then
        return text_rows(win, fold_start, first - 1), fold_start
      end
      return text_rows(win, lnum, first - 1)
    end
    local centered = M._topline(first, range_height, win_height, rows_above)
    local start = M._first_nonblank(first)
    local fill = fits and fill_above(win, first) or 0

    local function place(topline, cursor)
      -- The cursor first: Neovim would undo a scroll that leaves it off screen.
      vim.api.nvim_win_set_cursor(win, cursor)
      local topfill = topline == first and fill or 0
      vim.fn.winrestview({ topline = topline, topfill = topfill, skipcol = 0 })
      if fits then
        return M._is_visible(first, last)
      end
      return start_not_above(first)
    end

    local function try_topline(topline)
      local function try(cursor)
        return place(topline, cursor)
      end
      return (word ~= nil and try({ word[1], word[2] }))
        or try(start)
        or (fits and try_from_middle(win, first, last, range_height, try))
    end

    if try_topline(centered) then
      return
    end
    if fits then
      local function next_topline(lnum)
        return math.max(lnum, vim.fn.foldclosedend(lnum)) + 1
      end

      -- Try one candidate per side, above first. A closed fold takes one step.
      local above, below = centered - 1, next_topline(centered)
      while above >= 1 or below <= first do
        if above >= 1 then
          local rows, fold_start = rows_above(above)
          above = fold_start or above
          if rows + range_height > win_height then
            above = 0
          elseif try_topline(above) then
            return
          else
            above = above - 1
          end
        end
        if below <= first then
          if try_topline(below) then
            return
          end
          below = next_topline(below)
        end
      end
    end
    -- Column 0, as the indent alone may be taller than the window.
    place(centered, { first, 0 })
  end)
end

---@class explore_with_ai.core.focus.Range
---@field start integer 1-based
---@field end? integer inclusive, defaults to start
---@field symbol? string
---@field occurrence? integer

---@class explore_with_ai.core.focus.AppliedRange
---@field start integer
---@field end integer
---@field words integer[][] { line, start_col, end_col } as find_symbol returns them

---@class explore_with_ai.core.focus.Result
---@field ranges explore_with_ai.core.focus.AppliedRange[] in the caller's order

---@class explore_with_ai.core.focus.Miss
---@field index integer 1-based index of the first range that missed
---@field symbol string
---@field found integer

local function undo_state(buf)
  return vim.api.nvim_buf_call(buf, vim.fn.changenr)
end

-- An undo can report other lines than the edit did, so remember the ranges for
-- each undo state instead of computing them backwards. Neovim numbers the new
-- state before it reports an edit, but only after it reports an undo. So this
-- must run once the change is over.
local function settle(current)
  local now = undo_state(current.buf)
  if now ~= current.undo_state and current.saved[now] then
    current.ranges = vim.deepcopy(current.saved[now])
  else
    current.saved[now] = vim.deepcopy(current.ranges)
  end
  current.undo_state = now
  current.last_state = math.max(current.last_state, now)
end

local function clamp(r, total)
  r.start = math.min(r.start, total)
  r["end"] = math.max(r.start, math.min(r["end"], total))
end

---@param buf integer
---@param index integer
---@return {start: integer, end: integer}?
function M.range_at(buf, index)
  local current = state.current
  if buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  local r = current and current.buf == buf and current.ranges[index]
  if r and vim.api.nvim_buf_is_loaded(buf) then
    settle(current)
    r = current.ranges[index]
    clamp(r, vim.api.nvim_buf_line_count(buf))
    return { start = r.start, ["end"] = r["end"] }
  end
end

local function draw_ranges(current)
  local spans = {}
  local total = vim.api.nvim_buf_line_count(current.buf)
  for i, r in ipairs(current.ranges) do
    clamp(r, total)
    spans[i] = { r.start, r["end"] }
  end
  for _, id in ipairs(current.lines) do
    vim.api.nvim_buf_del_extmark(current.buf, M.ns, id)
  end
  current.lines = M._draw_lines(current.buf, M._merge_ranges(spans))
end

-- Map the inclusive endpoints separately. Insertions at either edge stay outside.
local function update(current, first, old, new)
  if old == new then
    return
  end
  local total = vim.api.nvim_buf_line_count(current.buf)
  for _, r in ipairs(current.ranges) do
    if r.start > old then
      r.start = r.start + new - old
    elseif r.start > first then
      r.start = math.min(r.start, math.max(first + 1, new))
    end
    if r["end"] > first and r["end"] >= old then
      r["end"] = r["end"] + new - old
    elseif r["end"] > first then
      r["end"] = math.min(r["end"], new)
    end
    clamp(r, total)
    -- step_in saves the words. Their highlights are extmarks and move by themselves.
    for _, word in ipairs(r.words) do
      if word[1] > old then
        word[1] = word[1] + new - old
      end
    end
  end
end

local function attach(buf)
  if state.focus_attached[buf] then
    return
  end
  local function redraw_soon()
    local current = state.current
    if not current or current.buf ~= buf or current.pending then
      return
    end
    current.pending = true
    vim.schedule(function()
      current.pending = nil
      if state.current ~= current then
        return
      end
      if not vim.api.nvim_buf_is_loaded(buf) then
        state.current = nil
        return
      end
      attach(buf)
      settle(current)
      draw_ranges(current)
    end)
  end
  local function changed(_, _, _, first, old, new)
    local current = state.current
    if not current or current.buf ~= buf then
      state.focus_attached[buf] = nil
      return true -- detaches; other callbacks cannot
    end
    local now = undo_state(buf)
    if now ~= current.undo_state then
      -- Several changes can arrive before settle() runs.
      if now > current.last_state then
        current.saved[current.undo_state] = vim.deepcopy(current.ranges) -- a new edit
      elseif current.saved[now] then
        current.ranges = vim.deepcopy(current.saved[now]) -- between two undos
      end
      current.undo_state = now
      current.last_state = math.max(current.last_state, now)
    end
    update(current, first, old, new)
    redraw_soon()
  end
  state.focus_attached[buf] = vim.api.nvim_buf_attach(buf, false, {
    on_lines = changed,
    on_reload = redraw_soon,
    on_detach = function()
      state.focus_attached[buf] = nil
      redraw_soon()
    end,
  })
end

--- Finds the symbols of the ranges without changing anything.
---@param buf integer
---@param ranges explore_with_ai.core.focus.Range[]
---@return explore_with_ai.core.focus.AppliedRange[]? applied
---@return explore_with_ai.core.focus.Miss? miss
function M.resolve(buf, ranges)
  local applied = {}
  for i, r in ipairs(ranges) do
    local last = r["end"] or r.start
    local words = {}
    if r.symbol ~= nil then
      local lines = vim.api.nvim_buf_get_lines(buf, r.start - 1, last, true)
      local matches, found = M.find_symbol(lines, r.start, r.symbol, r.occurrence)
      if matches == nil then
        return nil, { index = i, symbol = r.symbol, found = found }
      end
      words = matches
    end
    applied[i] = { start = r.start, ["end"] = last, words = words }
  end
  return applied
end

--- Restore resolved highlights without changing the view.
---@param buf integer
---@param applied explore_with_ai.core.focus.AppliedRange[]
function M.draw(buf, applied)
  M.clear()
  M.define_highlights()
  local current = { buf = buf, ranges = vim.deepcopy(applied), lines = {}, saved = {} }
  current.undo_state = undo_state(buf)
  current.last_state = vim.api.nvim_buf_call(buf, vim.fn.undotree).seq_last
  current.saved[current.undo_state] = vim.deepcopy(applied)
  state.current = current
  attach(buf)
  draw_ranges(current)
  for _, r in ipairs(applied) do
    M._draw_words(buf, r.words)
  end
end

--- Replaces the previous focus and brings the first range into view.
---@param win integer window ID, or 0 for the current window
---@param ranges explore_with_ai.core.focus.Range[]
---@return explore_with_ai.core.focus.Result? result
---@return explore_with_ai.core.focus.Miss? miss
function M.apply(win, ranges)
  local buf = vim.api.nvim_win_get_buf(win)
  local applied, miss = M.resolve(buf, ranges)
  -- A miss must leave the previous focus and the window untouched.
  if applied == nil then
    return nil, miss
  end
  M.draw(buf, applied)
  local first = applied[1]
  M._show(win, first.start, first["end"], first.words[1])
  vim.cmd.redraw()
  return { ranges = applied }
end

return M

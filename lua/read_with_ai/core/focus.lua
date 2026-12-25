--- Highlights the ranges the AI is talking about: a background on their lines,
--- and a stronger highlight on chosen symbols.
--- Holds no state; see docs/spec/lua.md (focus).
---@class read_with_ai.core.focus
---@field ns integer the namespace of every focus extmark
local M = {}

M.ns = vim.api.nvim_create_namespace("read_with_ai_focus")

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
---@package
---@param lines string[] the lines of the range
---@param first integer the 1-based line number of lines[1]
---@param symbol string
---@param occurrence? integer
---@return integer[][]? matches { line, start_col, end_col }: line 1-based, columns as _find_in_line
---@return integer found how many matches the range holds
function M._find_symbol(lines, first, symbol, occurrence)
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
function M._draw_lines(buf, merged)
  for _, r in ipairs(merged) do
    vim.api.nvim_buf_set_extmark(buf, M.ns, r[1] - 1, 0, {
      end_row = r[2],
      end_col = 0,
      hl_group = "ReadWithAiFocusLine",
      hl_eol = true,
      priority = PRIORITY_LINE,
    })
  end
end

--- Puts the symbol highlight on each match.
---@package
---@param buf integer
---@param words integer[][] { line, start_col, end_col } as _find_symbol returns them
function M._draw_words(buf, words)
  for _, w in ipairs(words) do
    vim.api.nvim_buf_set_extmark(buf, M.ns, w[1] - 1, w[2], {
      end_col = w[3],
      hl_group = "ReadWithAiFocusWord",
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

--- Defines the highlight groups, leaving alone those the user has defined.
--- Safe to call any number of times.
---
--- The definitions do not look at 'termguicolors': Neovim may turn it on only
--- after setup() has run, and a default definition does not replace an earlier
--- one. So each group carries both its GUI and its terminal colours.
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
  line.default = true
  vim.api.nvim_set_hl(0, "ReadWithAiFocusLine", line)
  vim.api.nvim_set_hl(0, "ReadWithAiFocusWord", {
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
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    end
  end
end

return M

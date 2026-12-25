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

return M

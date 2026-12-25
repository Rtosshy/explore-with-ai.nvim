--- Text wrapping for virtual lines, which Neovim does not wrap itself.
---@class explore_with_ai.core.layout
local M = {}

---@class explore_with_ai.core.layout.Char
---@field text string one character with its combining characters
---@field width integer screen cells
---@field blank boolean
---@field wide boolean a double-width character: a line may break on either side

---@package
---@param line string without line breaks
---@return explore_with_ai.core.layout.Char[]
function M._chars(line)
  local chars = {}
  for i, text in ipairs(vim.fn.split(line, "\\zs")) do
    local ascii = text:match("^[ -~]$") ~= nil
    local width = ascii and 1 or vim.fn.strdisplaywidth(text)
    chars[i] = {
      text = text,
      width = width,
      blank = text == " ",
      -- Control characters also take two cells, as in ^A.
      wide = width == 2 and text:byte() >= 0x80,
    }
  end
  return chars
end

--- Returns the last character of the row that starts at `first`.
---@package
---@param chars explore_with_ai.core.layout.Char[]
---@param first integer
---@param width integer
---@return integer
function M._row_end(chars, first, width)
  local used, last = 0, first - 1
  while chars[last + 1] and used + chars[last + 1].width <= width do
    last = last + 1
    used = used + chars[last].width
  end
  if last < first then
    return first -- one character wider than the row
  end
  if last == #chars or chars[last + 1].blank then
    return last
  end
  -- Breaking inside the indent would leave an empty row.
  local text = first
  while text < last and chars[text].blank do
    text = text + 1
  end
  for i = last, text, -1 do
    if chars[i].blank or chars[i].wide or chars[i + 1].wide then
      return i
    end
  end
  return last
end

---@param chars explore_with_ai.core.layout.Char[]
---@param first integer
---@return integer
local function skip_blanks(chars, first)
  while chars[first] and chars[first].blank do
    first = first + 1
  end
  return first
end

---@package
---@param line string without line breaks
---@param width integer at least 1
---@return string[]
function M._wrap_line(line, width)
  local chars = M._chars(line)
  local first = skip_blanks(chars, 1)
  if first > #chars then
    return { "" }
  end
  -- Keep the indent only when it leaves room for text.
  if first - 1 + chars[first].width <= width then
    first = 1
  end
  local rows = {}
  while first <= #chars do
    local last = M._row_end(chars, first, width)
    local row = {}
    for i = first, last do
      row[#row + 1] = chars[i].text
    end
    rows[#rows + 1] = (table.concat(row):gsub(" +$", ""))
    first = skip_blanks(chars, last + 1)
  end
  return rows
end

--- Splits `text` into rows of at most `width` screen cells. Only a single
--- character that is wider than `width` can exceed it.
---@param text string
---@param width integer values below 1 count as 1
---@return string[]
function M.wrap(text, width)
  width = math.max(width, 1)
  -- A tab's width depends on its column, which is not known for virtual lines.
  text = text:gsub("\r\n", "\n"):gsub("\t", "    ")
  local rows = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    vim.list_extend(rows, M._wrap_line(line, width))
  end
  return rows
end

return M

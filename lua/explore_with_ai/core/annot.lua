--- Shows annotations as virtual lines or end-of-line notes next to the code.
---
--- Two namespaces: `ns` holds one mark per annotation that only follows its
--- line, `ns_view` holds the decorations, which are redrawn from scratch.
--- Holds no state; see docs/spec/lua.md (annotate).
---@class explore_with_ai.core.annot
---@field ns integer
---@field ns_view integer
local M = {}

local layout = require("explore_with_ai.core.layout")

M.ns = vim.api.nvim_create_namespace("explore_with_ai_annot")
M.ns_view = vim.api.nvim_create_namespace("explore_with_ai_annot_view")

local SIGN = "▍ "
-- The indent gives way when it would leave less room for text than this.
local MIN_TEXT_WIDTH = 20

---@alias explore_with_ai.core.annot.Position "above"|"below"|"eol"

---@class explore_with_ai.core.annot.Item
---@field id integer
---@field extmark_id integer from track()
---@field text string
---@field position explore_with_ai.core.annot.Position

local BODY = "ExploreWithAiAnnotation"
local BORDER = "ExploreWithAiAnnotationBorder"
local TITLE = "ExploreWithAiAnnotationTitle"
local SIGN_HL = "ExploreWithAiAnnotationSign"
local ID = "ExploreWithAiAnnotationId"

function M.define_highlights()
  vim.api.nvim_set_hl(0, BODY, { default = true, link = "NormalFloat" })
  vim.api.nvim_set_hl(0, BORDER, { default = true, link = "FloatBorder" })
  vim.api.nvim_set_hl(0, TITLE, { default = true, link = "FloatTitle" })
  vim.api.nvim_set_hl(0, SIGN_HL, { default = true, link = "DiagnosticInfo" })
  vim.api.nvim_set_hl(0, ID, { default = true, link = "Comment" })
end

--- Starts following a line.
---@param buf integer
---@param line integer 1-based
---@return integer extmark_id
function M.track(buf, line)
  return vim.api.nvim_buf_set_extmark(buf, M.ns, line - 1, 0, {})
end

---@param buf integer
---@param extmark_id integer
function M.untrack(buf, extmark_id)
  if vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_del_extmark(buf, M.ns, extmark_id)
  end
end

--- The line a mark is on now, or nil when it is gone with the buffer's content.
---@param buf integer
---@param extmark_id integer
---@return integer? line 1-based
function M.line(buf, extmark_id)
  if not vim.api.nvim_buf_is_loaded(buf) then
    return nil
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(buf, M.ns, extmark_id, {})
  if pos[1] == nil then
    return nil
  end
  -- Deleting the last lines can leave the mark behind the end of the buffer.
  return math.min(pos[1] + 1, vim.api.nvim_buf_line_count(buf))
end

local borders = {
  rounded = { "╭", "─", "╮", "│", "╯", "─", "╰", "│" },
  single = { "┌", "─", "┐", "│", "┘", "─", "└", "│" },
  double = { "╔", "═", "╗", "║", "╝", "═", "╚", "║" },
  bold = { "┏", "━", "┓", "┃", "┛", "━", "┗", "┃" },
  solid = { " ", " ", " ", " ", " ", " ", " ", " " },
}

local function background(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false }).bg
end

--- Also used on every redraw. Only invisible borders need a colour check.
---@package
---@param option string
---@return string
function M._border(option)
  if option == "" or option == "none" or option == "shadow" or option == "solid" then
    local bg = background(BODY)
    if not bg or bg == background("Normal") then
      return "rounded"
    end
    return option == "solid" and "solid" or "none"
  end
  return option
end

---@package
---@param style string
---@return string[]?
function M._border_chars(style)
  if style == "none" then
    return {}
  end
  local chars = borders[style] or vim.split(style, ",", { plain = true })
  if #chars ~= 8 then
    return nil
  end
  for _, char in ipairs(chars) do
    if vim.fn.strdisplaywidth(char) ~= 1 then
      return nil
    end
  end
  return chars
end

local function fit_indent(indent, room)
  return math.max(0, math.min(indent, room - MIN_TEXT_WIDTH))
end

local function signed_lines(text, width, indent)
  local room = width - vim.fn.strdisplaywidth(SIGN)
  indent = fit_indent(indent, room)
  local rows = {}
  for i, row in ipairs(layout.wrap(text, room - indent)) do
    -- At the very edge even a single wide character may not fit beside the sign.
    local size = vim.fn.strdisplaywidth(row)
    rows[i] = {
      { (" "):rep(indent) },
      { size <= room and SIGN or "", "ExploreWithAiAnnotationSign" },
      { size <= width and row or "", BODY },
    }
  end
  return rows
end

local function padded(text, width)
  return " " .. text .. (" "):rep(width - vim.fn.strdisplaywidth(text) + 1)
end

--- The virtual lines of one annotation. An empty border has no edges.
---@package
---@param id integer
---@param text string
---@param width integer screen cells of the window's text area
---@param indent integer screen cells of the annotated line's indent
---@param border? string[] clockwise from top left, nil for unusable characters
---@return (string|string[])[][][] virt_lines
function M._virt_lines(id, text, width, indent, border)
  local framed = border and #border > 0
  local room = width - (framed and 4 or 2)
  if not border or room < MIN_TEXT_WIDTH then
    return signed_lines(text, width, indent)
  end

  indent = fit_indent(indent, room)
  local margin = { (" "):rep(indent) }
  local lines = layout.wrap(text, math.min(80, room - indent))
  local title = "AI " .. id
  if framed then
    title = " " .. title .. " "
  end
  local size = vim.fn.strdisplaywidth(title)
  local longest = size
  for _, line in ipairs(lines) do
    longest = math.max(longest, vim.fn.strdisplaywidth(line))
  end

  if longest > room - indent then
    return signed_lines(text, width, indent)
  end

  -- Keep the box background when the border or title only sets a foreground.
  local border_hl = { BODY, BORDER }
  local title_hl = { BODY, TITLE }
  local rows = {}
  if framed then
    rows[1] = {
      margin,
      { border[1] .. border[2], border_hl },
      { title, title_hl },
      { border[2]:rep(longest - size + 1) .. border[3], border_hl },
    }
  else
    rows[1] =
      { margin, { " ", BODY }, { title, title_hl }, { (" "):rep(longest - size + 1), BODY } }
  end
  for _, line in ipairs(lines) do
    local body = { padded(line, longest), BODY }
    rows[#rows + 1] = framed
        and { margin, { border[8], border_hl }, body, { border[4], border_hl } }
      or { margin, body }
  end
  if framed then
    rows[#rows + 1] =
      { margin, { border[7] .. border[6]:rep(longest + 2) .. border[5], border_hl } }
  end
  return rows
end

--- Opens the closed folds around a line, as nothing inside them is shown. Unlike
--- zv, this neither moves the cursor nor opens more than needed.
---@param win integer
---@param line integer 1-based
function M.open_folds(win, line)
  vim.api.nvim_win_call(win, function()
    while vim.fn.foldclosed(line) ~= -1 do
      vim.cmd(("%dfoldopen"):format(line))
    end
  end)
end

--- Virtual lines above line 1 stay hidden while line 1 is at the top of the
--- window, unless 'topfill' makes room for them.
---@param win integer
function M.show_above_first_line(win)
  vim.api.nvim_win_call(win, function()
    local view = vim.fn.winsaveview()
    if view.topline ~= 1 then
      return
    end
    local fill = vim.api.nvim_win_text_height(0, { start_row = 0, end_row = 0 }).fill
    if view.topfill ~= fill then
      vim.fn.winrestview({ topfill = fill })
    end
  end)
end

---@param buf integer
function M.erase(buf)
  if vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_clear_namespace(buf, M.ns_view, 0, -1)
  end
end

---@param buf integer
---@param preferred? integer
---@return integer? win the window whose width counts
---@return integer? width screen cells of its text area
---@return integer[] wins all windows that show the buffer
local function choose_window(buf, preferred)
  local wins = vim.api.nvim_buf_is_loaded(buf) and vim.fn.win_findbuf(buf) or {}
  local win = vim.list_contains(wins, preferred) and preferred or wins[1]
  if win == nil then
    return nil, nil, wins
  end
  local width = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
  return win, width, wins
end

--- What the drawing of a buffer depends on.
---@class explore_with_ai.core.annot.Drawn
---@field tick? integer
---@field width? integer nil when no window showed the buffer
---@field tabs? string the options that decide how wide a tab in the indent is
---@field winborder? string
---@field style? string
---@field ambiwidth? string
---@field above_first? integer virtual lines above line 1

---@param buf integer
---@return string
local function tab_options(buf)
  return vim.bo[buf].tabstop .. ":" .. vim.bo[buf].vartabstop
end

--- Check the text, available space and border without laying out the annotations.
---@param buf integer
---@param drawn explore_with_ai.core.annot.Drawn
---@param preferred? integer as for draw()
---@return boolean
function M.is_stale(buf, drawn, preferred)
  local _, width = choose_window(buf, preferred)
  return width ~= nil
    and (
      width ~= drawn.width
      or vim.api.nvim_buf_get_changedtick(buf) ~= drawn.tick
      or tab_options(buf) ~= drawn.tabs
      or vim.o.winborder ~= drawn.winborder
      or vim.o.ambiwidth ~= drawn.ambiwidth
      or M._border(drawn.winborder) ~= drawn.style
    )
end

---@param win integer
---@param line integer
---@param width integer
---@return integer
local function eol_room(win, line, width)
  return vim.api.nvim_win_call(win, function()
    local used = vim.fn.virtcol({ line, "$" }) - 1
    if vim.wo.wrap and used > 0 and width > 0 then
      -- An exact fill ends on the last cell, not on a new screen row.
      used = (used - 1) % width + 1
    end
    return width - used - 1 -- Neovim leaves a cell before eol virtual text.
  end)
end

local function truncate(text, cap)
  local prefix = {}
  local room = cap - vim.fn.strdisplaywidth("…")
  for _, char in ipairs(vim.fn.split(text, "\\zs")) do
    room = room - vim.fn.strdisplaywidth(char)
    if room < 0 then
      break
    end
    prefix[#prefix + 1] = char
  end
  return table.concat(prefix) .. "…"
end

local function text_cap(widths, room)
  -- Give short notes their full width before sharing the rest equally.
  table.sort(widths)
  for i, width in ipairs(widths) do
    local share = math.floor(room / (#widths - i + 1))
    if width > share then
      return share
    end
    room = room - width
  end
  return nil
end

---@package
---@param items explore_with_ai.core.annot.Item[]
---@param room integer
---@return (string|string[])[][]? chunks nil to draw all notes above the line
function M._eol_text(items, room)
  local notes, widths = {}, {}
  local available = room
  for i, item in ipairs(items) do
    local id = tostring(item.id)
    local text = item.text:gsub("\t", " ")
    local width = vim.fn.strdisplaywidth(text)
    notes[i] = { id = id, text = text, width = width }
    widths[i] = width
    available = available - vim.fn.strdisplaywidth("▍ " .. id .. " ")
  end

  local cap = text_cap(widths, available)
  if cap and (room < MIN_TEXT_WIDTH or cap < 4) then
    return nil
  end

  local chunks = {}
  for _, note in ipairs(notes) do
    local text = cap and note.width > cap and truncate(note.text, cap) or note.text
    chunks[#chunks + 1] = { "▍", { BODY, SIGN_HL } }
    chunks[#chunks + 1] = { text .. " ", BODY }
    chunks[#chunks + 1] = { note.id, { BODY, ID } }
    chunks[#chunks + 1] = { " ", BODY }
  end
  return chunks
end

-- Decide for the whole line before merging any overflow with above annotations.
local function draw_eol(buf, items, win, width)
  local notes, shown = {}, {}
  for _, item in ipairs(items) do
    if item.position == "eol" then
      local line = M.line(buf, item.extmark_id)
      if line then
        notes[line] = notes[line] or {}
        table.insert(notes[line], item)
      end
    end
  end
  for line, group in pairs(notes) do
    local chunks = M._eol_text(group, eol_room(win, line, width))
    if chunks then
      vim.api.nvim_buf_set_extmark(buf, M.ns_view, line - 1, 0, {
        virt_text = chunks,
        virt_text_pos = "eol",
      })
      shown[line] = true
    end
  end
  return shown
end

--- Redraws the annotations of a buffer. Draws nothing while no window shows it.
---@param buf integer
---@param items explore_with_ai.core.annot.Item[] all of the buffer's, in the order to show them
---@param preferred? integer the window whose width counts, if it shows the buffer
---@param previous? explore_with_ai.core.annot.Drawn
---@return explore_with_ai.core.annot.Drawn
function M.draw(buf, items, preferred, previous)
  M.erase(buf)
  local win, width, wins = choose_window(buf, preferred)
  if win == nil or #items == 0 then
    return {}
  end

  -- Neovim does not keep the order of several virt_lines extmarks on one line,
  -- so one extmark per line and position holds all of them.
  local style = M._border(vim.o.winborder)
  local border = M._border_chars(style)
  local shown = draw_eol(buf, items, win, width)
  local groups = {}
  for _, item in ipairs(items) do
    local line = M.line(buf, item.extmark_id)
    if line and not (item.position == "eol" and shown[line]) then
      local position = item.position == "eol" and "above" or item.position
      local key = line .. position
      groups[key] = groups[key] or { line = line, above = position == "above", rows = {} }
      local indent = vim.api.nvim_win_call(win, function()
        return vim.fn.indent(line)
      end)
      local text = item.position == "eol" and item.text:gsub("\t", " ") or item.text
      vim.list_extend(groups[key].rows, M._virt_lines(item.id, text, width, indent, border))
    end
  end
  for _, group in pairs(groups) do
    vim.api.nvim_buf_set_extmark(buf, M.ns_view, group.line - 1, 0, {
      virt_lines = group.rows,
      virt_lines_above = group.above,
    })
  end
  local above_first = groups["1above"] and #groups["1above"].rows or 0
  -- Not on every drawing: the user may have scrolled those lines away.
  if above_first > 0 and above_first ~= (previous or {}).above_first then
    for _, shown in ipairs(wins) do
      M.show_above_first_line(shown)
    end
  end
  return {
    tick = vim.api.nvim_buf_get_changedtick(buf),
    width = width,
    tabs = tab_options(buf),
    winborder = vim.o.winborder,
    style = style,
    ambiwidth = vim.o.ambiwidth,
    above_first = above_first,
  }
end

return M

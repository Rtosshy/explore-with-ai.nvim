--- Shows annotations as virtual lines next to the code.
---
--- Two namespaces: `ns` holds one mark per annotation that only follows its
--- line, `ns_view` holds the virtual lines, which are redrawn from scratch.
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

---@alias explore_with_ai.core.annot.Position "above"|"below"

---@class explore_with_ai.core.annot.Item
---@field extmark_id integer from track()
---@field text string
---@field position explore_with_ai.core.annot.Position

--- The public groups are defaults, so a user's own definition survives a
--- background change. The Auto group carries the computed colour.
function M.define_highlights()
  local light = vim.o.background == "light"
  vim.api.nvim_set_hl(0, "ExploreWithAiAnnotationAuto", {
    fg = light and "#3f6e1f" or "#98bb6c",
    italic = true,
    ctermfg = light and 22 or 107,
    cterm = { italic = true },
  })
  vim.api.nvim_set_hl(
    0,
    "ExploreWithAiAnnotation",
    { default = true, link = "ExploreWithAiAnnotationAuto" }
  )
  vim.api.nvim_set_hl(0, "ExploreWithAiAnnotationSign", { default = true, link = "DiagnosticInfo" })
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

--- The virtual lines of one annotation.
---@package
---@param text string
---@param width integer screen cells of the window's text area
---@param indent integer screen cells of the annotated line's indent
---@return string[][][] virt_lines
function M._virt_lines(text, width, indent)
  local room = width - vim.fn.strdisplaywidth(SIGN)
  indent = math.max(0, math.min(indent, room - MIN_TEXT_WIDTH))
  local rows = {}
  for i, row in ipairs(layout.wrap(text, room - indent)) do
    rows[i] = {
      { (" "):rep(indent) },
      { SIGN, "ExploreWithAiAnnotationSign" },
      { row, "ExploreWithAiAnnotation" },
    }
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
---@field above_first? integer virtual lines above line 1

---@param buf integer
---@return string
local function tab_options(buf)
  return vim.bo[buf].tabstop .. ":" .. vim.bo[buf].vartabstop
end

--- Whether a buffer has to be drawn again: its text changed, or the room for
--- text did, which also happens when a sign or number column appears.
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
    )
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
  local groups = {}
  for _, item in ipairs(items) do
    local line = M.line(buf, item.extmark_id)
    if line then
      local key = line .. item.position
      groups[key] = groups[key] or { line = line, above = item.position == "above", rows = {} }
      local indent = vim.api.nvim_win_call(win, function()
        return vim.fn.indent(line)
      end)
      vim.list_extend(groups[key].rows, M._virt_lines(item.text, width, indent))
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
    above_first = above_first,
  }
end

return M

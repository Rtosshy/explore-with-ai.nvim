---@class explore_with_ai.state.Annotation: explore_with_ai.core.annot.Item
---@field buf integer

---@class explore_with_ai.state
---@field stack explore_with_ai.state.Frame[]
---@field win? integer
---@field current? { buf: integer, ranges: explore_with_ai.core.focus.AppliedRange[] }
---@field annotations table<integer, explore_with_ai.state.Annotation>
---@field next_annotation integer IDs are never reused
---@field hidden boolean whether the user has hidden the annotations
---@field drawn table<integer, explore_with_ai.core.annot.Drawn> by buffer, while it has annotations to show
local M = {
  stack = {},
  annotations = {},
  next_annotation = 1,
  hidden = false,
  drawn = {},
}

---@class explore_with_ai.state.Frame
---@field buf integer
---@field path string
---@field view table
---@field mark integer
---@field topline integer
---@field focus table[]
---@field positions table<integer, integer[]>

local function namespace()
  return vim.api.nvim_create_namespace("explore_with_ai_stack")
end

---@param win integer
---@param line integer
---@param col integer
---@return explore_with_ai.state.Frame
function M.capture(win, line, col)
  local buf = vim.api.nvim_win_get_buf(win)
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local positions = {}
  local function mark(row, byte, opts)
    local id = vim.api.nvim_buf_set_extmark(buf, namespace(), row - 1, byte, opts or {})
    positions[id] = { row, byte, opts and opts.end_col }
    return id
  end
  local focus = {}
  if M.current and M.current.buf == buf then
    local total = vim.api.nvim_buf_line_count(buf)
    for _, range in ipairs(M.current.ranges) do
      local words = {}
      for _, word in ipairs(range.words) do
        if word[1] <= total then
          table.insert(words, mark(word[1], word[2], { end_col = word[3], strict = false }))
        end
      end
      table.insert(focus, {
        first = mark(math.min(total, range.start), 0),
        last = mark(math.min(total, range["end"]), 0),
        words = words,
      })
    end
  end
  return {
    buf = buf,
    path = vim.api.nvim_buf_get_name(buf),
    view = view,
    mark = mark(line, col),
    topline = mark(view.topline, 0),
    focus = focus,
    positions = positions,
  }
end

---@param frame explore_with_ai.state.Frame
function M.release(frame)
  if vim.api.nvim_buf_is_loaded(frame.buf) then
    for id in pairs(frame.positions) do
      vim.api.nvim_buf_del_extmark(frame.buf, namespace(), id)
    end
  end
end

---@param frame explore_with_ai.state.Frame
---@param buf integer
---@return table view
---@return explore_with_ai.core.focus.AppliedRange[] ranges
function M.restore(frame, buf)
  local total = vim.api.nvim_buf_line_count(buf)
  local function resolve(id)
    local saved = frame.positions[id]
    local pos = buf == frame.buf
        and vim.api.nvim_buf_get_extmark_by_id(buf, namespace(), id, { details = true })
      or {}
    local row = math.min(total, pos[1] and pos[1] + 1 or saved[1])
    local col = pos[2] or saved[2]
    if saved[3] then
      local finish = pos[3] and pos[3].end_col or saved[3]
      local text = vim.api.nvim_buf_get_lines(buf, row - 1, row, true)[1]
      if finish > col and finish <= #text and (not pos[3] or pos[3].end_row == row - 1) then
        return row, col, finish
      end
    end
    return row, col
  end
  local view = frame.view
  view.lnum, view.col = resolve(frame.mark)
  view.topline = resolve(frame.topline)
  view.curswant, view.coladd = view.col, 0
  local ranges = {}
  for _, range in ipairs(frame.focus) do
    local words = {}
    for _, id in ipairs(range.words) do
      local row, col, finish = resolve(id)
      if finish then
        table.insert(words, { row, col, finish })
      end
    end
    table.insert(
      ranges,
      { start = resolve(range.first), ["end"] = resolve(range.last), words = words }
    )
  end
  M.release(frame)
  return view, ranges
end

return M

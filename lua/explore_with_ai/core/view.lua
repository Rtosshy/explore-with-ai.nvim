---@class explore_with_ai.core.view
local M = {}

local api = vim.api
local utf8 = require("explore_with_ai.core.text").utf8

---@class explore_with_ai.core.view.Row
---@field buf integer
---@field lnum integer
---@field path integer[]
---@field text string
---@field pad integer
---@field header? string

---@class explore_with_ai.core.view.View
---@field win integer
---@field buf integer
---@field layout "replace"|"split"
---@field origin table
---@field rows explore_with_ai.core.view.Row[]
---@field expansions table<integer, table>
---@field next_id integer

---@param buf integer
---@param first integer
---@param lines string[]
---@param path? integer[]
---@param pad? integer
---@return explore_with_ai.core.view.Row[]
function M.rows(buf, first, lines, path, pad)
  local rows = {}
  for i, text in ipairs(lines) do
    rows[i] = { buf = buf, lnum = first + i - 1, text = text, path = path or {}, pad = pad or 0 }
  end
  return rows
end

---@param row explore_with_ai.core.view.Row
---@return integer
function M.id(row)
  return row.path[#row.path] or 0
end

--- Select the deepest matching line before counting occurrences within it.
---@param rows explore_with_ai.core.view.Row[]
---@param symbol string
---@param occurrence integer
---@param line? integer
---@param id? integer
---@param ranges? table[]
---@return integer? index
---@return integer? col
---@return integer found
function M.find(rows, symbol, occurrence, line, id, ranges)
  local focus = require("explore_with_ai.core.focus")
  local best, col, found = nil, nil, 0
  for i, row in ipairs(rows) do
    local eligible = not ranges
      or vim.iter(ranges):any(function(r)
        return row.lnum >= r.start and row.lnum <= (r["end"] or r.start)
      end)
    if eligible and (not id or M.id(row) == id) and (not line or row.lnum == line) then
      local matches, count = focus.find_symbol({ row.text }, i, symbol)
      if line then
        if matches and (not best or #row.path > #rows[best].path) then
          best, found = i, count
          col = matches[occurrence] and matches[occurrence][2]
        end
      elseif matches and found + count >= occurrence then
        return i, matches[occurrence - found][2], found + count
      else
        found = found + count
      end
    end
  end
  return col and best, col, found
end

---@param view explore_with_ai.core.view.View
---@param index integer
---@param col integer
---@return table? expansion
---@return integer? first
function M.existing(view, index, col)
  local row = view.rows[index]
  for i = index + 1, #view.rows do
    local child = view.rows[i]
    if #child.path <= #row.path then
      break
    end
    if child.header and #child.path == #row.path + 1 then
      local exp = view.expansions[M.id(child)]
      if exp.call.col == col then
        return exp, i
      end
    end
  end
end

--- Build a replacement list so failed lookups never mutate the visible tree.
---@param view explore_with_ai.core.view.View
---@param index integer
---@param col integer
---@param exp table
---@param lines string[]
---@param indent integer
---@return explore_with_ai.core.view.View
---@return integer first
function M.insert(view, index, col, exp, lines, indent)
  local call = view.rows[index]
  local path = vim.list_extend(vim.list_slice(call.path), { view.next_id })
  local after = index
  while view.rows[after + 1] and #view.rows[after + 1].path > #call.path do
    after = after + 1
  end
  exp.id, exp.depth, exp.parent = view.next_id, #path, M.id(call)
  exp.call = { path = call.path, buf = call.buf, lnum = call.lnum, col = col }
  local body = M.rows(exp.buf, exp.start, lines, path, call.pad + indent)
  body[1].header = ("┌─ [%d] %s  %s:%d"):format(exp.id, exp.symbol, exp.file, exp.line)
  local rows = vim.list_slice(view.rows, 1, after)
  vim.list_extend(rows, body)
  vim.list_extend(rows, view.rows, after + 1)
  local expansions = vim.tbl_extend("force", view.expansions, { [exp.id] = exp })
  return vim.tbl_extend(
    "force",
    view,
    { rows = rows, expansions = expansions, next_id = exp.id + 1 }
  ),
    after + 1
end

---@param view explore_with_ai.core.view.View
---@param id integer
---@return explore_with_ai.core.view.View
---@return integer[] closed
---@return integer index
function M.collapse(view, id)
  local call = view.expansions[id].call
  local rows, closed, expansions = {}, {}, vim.tbl_extend("force", {}, view.expansions)
  local index
  for _, row in ipairs(view.rows) do
    if vim.list_contains(row.path, id) then
      if row.header then
        local removed = M.id(row)
        expansions[removed] = nil
        table.insert(closed, removed)
      end
    else
      table.insert(rows, row)
      if row.lnum == call.lnum and row.buf == call.buf and vim.deep_equal(row.path, call.path) then
        index = #rows
      end
    end
  end
  return vim.tbl_extend("force", view, { rows = rows, expansions = expansions }), closed, index
end

---@param view explore_with_ai.core.view.View
---@param file string
---@param start integer
---@return table
function M.page(view, file, start)
  local rows, expansions = {}, {}
  for i, row in ipairs(view.rows) do
    local id = M.id(row)
    if row.header then
      local exp = view.expansions[id]
      table.insert(expansions, {
        id = id,
        parent = exp.parent,
        depth = exp.depth,
        symbol = exp.symbol,
        file = exp.file,
        line = exp.line,
      })
    end
    if i >= start and i < start + 500 then
      table.insert(rows, { id = id, line = row.lnum, text = utf8(row.text) })
    end
  end
  return {
    file = file,
    rows = rows,
    expansions = expansions,
    start = start,
    total = #view.rows,
    next = start + #rows <= #view.rows and start + #rows or nil,
  }
end

---@param v explore_with_ai.core.view.View
---@param exp table
---@return table
function M.result(v, exp)
  local lines = {}
  for _, row in ipairs(v.rows) do
    if M.id(row) == exp.id then
      table.insert(lines, utf8(row.text))
      if #lines == 500 then
        break
      end
    end
  end
  return {
    id = exp.id,
    depth = exp.depth,
    symbol = exp.symbol,
    file = exp.file,
    line = exp.line,
    start = exp.start,
    ["end"] = exp.start + #lines - 1,
    total = exp.total,
    lines = lines,
    next = exp.count > #lines and exp.start + #lines or nil,
  }
end

---@param view explore_with_ai.core.view.View
function M.draw(view)
  local buf = view.buf
  local ns = api.nvim_create_namespace("explore_with_ai_view")
  local lines = vim.tbl_map(function(row)
    return row.text
  end, view.rows)
  vim.bo[buf].modifiable = true
  local ok, err = pcall(api.nvim_buf_set_lines, buf, 0, -1, true, lines)
  vim.bo[buf].modifiable = false
  if not ok then
    error(err, 0)
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for i, row in ipairs(view.rows) do
    local depth = #row.path
    if depth > 0 then
      local pad = (" "):rep(row.pad)
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        line_hl_group = "ExploreWithAiExp" .. math.min(depth, 5),
        virt_text = { { pad .. ("│"):rep(depth), "Comment" } },
        virt_text_pos = "inline",
        virt_lines_above = true,
        virt_lines = row.header and { { { pad .. row.header, "Title" } } } or nil,
      })
    end
  end
end

---@param view explore_with_ai.core.view.View
---@param call integer
---@param first integer
---@param count integer
function M.reveal(view, call, first, count)
  api.nvim_win_call(view.win, function()
    api.nvim_win_set_cursor(0, { first, 0 })
    local height = api.nvim_win_get_height(0)
    local size =
      api.nvim_win_text_height(0, { start_row = call - 1, end_row = first + count - 2 }).all
    local top = vim.fn.line("w0")
    if size >= height or top > call then
      top = call
    else
      while
        top < call
        and api.nvim_win_text_height(0, { start_row = top - 1, end_row = first + count - 2 }).all
          > height
      do
        top = top + 1
      end
    end
    vim.fn.winrestview({ topline = top, topfill = view.rows[top].header and 1 or 0 })
  end)
end

---@param row? explore_with_ai.core.view.Row
---@param virtual integer
---@return string
function M.statuscolumn(row, virtual)
  return row and virtual == 0 and tostring(row.lnum) .. " " or ""
end

return M

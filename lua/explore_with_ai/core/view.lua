---@class explore_with_ai.core.view
local M = {}

local api = vim.api
local utf8 = require("explore_with_ai.core.text").utf8

---@class explore_with_ai.core.view.Folded
---@field buf integer
---@field start integer
---@field end integer
---@field lines string[]

---@class explore_with_ai.core.view.Row
---@field buf integer
---@field lnum integer
---@field path integer[]
---@field text string
---@field pad integer
---@field header? string
---@field folded? explore_with_ai.core.view.Folded

---@class explore_with_ai.core.view.View
---@field win integer
---@field buf integer
---@field layout "replace"|"split"
---@field origin table
---@field rows explore_with_ai.core.view.Row[]
---@field expansions table<integer, table>
---@field next_id integer

---@class explore_with_ai.core.view.Call
---@field lnum integer
---@field col integer
---@field symbol string

local call_nodes = {
  call_expression = true,
  function_call = true,
  call = true,
  method_call_expression = true,
}

local identifier_nodes = {
  identifier = true,
  field_identifier = true,
  property_identifier = true,
}

local skip_keywords = {
  ["if"] = true,
  ["elseif"] = true,
  ["while"] = true,
  ["for"] = true,
  ["switch"] = true,
  ["return"] = true,
  ["catch"] = true,
  ["sizeof"] = true,
  ["typeof"] = true,
  ["function"] = true,
  ["func"] = true,
  ["fn"] = true,
  ["def"] = true,
}

local decl_keywords = {
  ["function"] = true,
  ["func"] = true,
  ["fn"] = true,
  ["def"] = true,
}

---@param node TSNode
---@return boolean
function M.is_call(node)
  return call_nodes[node:type()] == true
end

---@param node TSNode
---@return TSNode?
function M.callee_node(node)
  local target = node:type() == "method_call_expression" and node:field("name")[1]
    or node:field("function")[1]
    or node:field("name")[1]
  while target do
    local kind = target:type()
    if identifier_nodes[kind] then
      return target
    end
    if kind == "index_expression" or kind == "index_list_expression" then
      target = target:field("operand")[1]
    elseif kind == "generic_function" then
      target = target:field("function")[1]
    elseif
      kind == "selector_expression"
      or kind == "dot_index_expression"
      or kind == "field_expression"
    then
      target = target:field("field")[1]
    elseif kind == "method_index_expression" then
      target = target:field("method")[1]
    elseif kind == "scoped_identifier" or kind == "qualified_identifier" then
      target = target:field("name")[1]
    elseif kind == "attribute" then
      target = target:field("attribute")[1]
    elseif kind == "member_expression" then
      target = target:field("property")[1]
    elseif kind == "parenthesized_expression" then
      target = target:named_child(0)
    else
      return nil
    end
  end
end

--- Fallback call scanner for buffers without an active treesitter parser.
---@package
---@param lines string[]
---@param first integer
---@return explore_with_ai.core.view.Call[]
function M._fallback_calls(lines, first)
  local calls = {}
  for i, text in ipairs(lines) do
    local lnum = first + i - 1
    for pos, name in text:gmatch("()([%a_][%w_]*)%s*%(") do
      local b = text:byte(pos - 1)
      local prev_ident = b ~= nil
        and (b >= 0x80 or text:sub(pos - 1, pos - 1):match("[%w_]") ~= nil)
      local prev = text:sub(1, pos - 1):match("([%a_][%w_]*)%s*$")
      if not prev_ident and not skip_keywords[name] and not (prev and decl_keywords[prev]) then
        calls[#calls + 1] = { lnum = lnum, col = pos - 1, symbol = name }
      end
    end
  end
  return calls
end

--- Collects candidate function calls in `[first, last]` (1-based, inclusive),
--- ordered by line and byte column.
---@param buf integer
---@param first integer
---@param last integer
---@return explore_with_ai.core.view.Call[]
function M.calls(buf, first, last)
  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  local parsed, trees = false, nil
  if ok and parser then
    parsed, trees = pcall(parser.parse, parser)
  end
  local tree = parsed and trees and trees[1]
  if not tree then
    return M._fallback_calls(api.nvim_buf_get_lines(buf, first - 1, last, true), first)
  end
  local found, seen = {}, {}
  local min_row, max_row = first - 1, last - 1
  local function visit(node)
    local s_row, _, e_row = node:range()
    if e_row < min_row or s_row > max_row then
      return
    end
    if M.is_call(node) then
      local ident = M.callee_node(node)
      if ident then
        local row, col, end_row = ident:range()
        if row == end_row and row >= min_row and row <= max_row then
          local key = row .. ":" .. col
          if not seen[key] then
            local symbol = vim.treesitter.get_node_text(ident, buf)
            if symbol ~= "" and not symbol:find("[\r\n%z]") then
              seen[key] = true
              found[#found + 1] = { lnum = row + 1, col = col, symbol = symbol }
            end
          end
        end
      end
    end
    for child in node:iter_children() do
      if child:named() then
        visit(child)
      end
    end
  end
  visit(tree:root())
  table.sort(found, function(a, b)
    if a.lnum == b.lnum then
      return a.col < b.col
    end
    return a.lnum < b.lnum
  end)
  return found
end

--- Count only whole symbols, using the same byte offsets as find().
---@param text string
---@param symbol string
---@param col integer
---@return integer?
function M.occurrence(text, symbol, col)
  local matches = require("explore_with_ai.core.focus").find_symbol({ text }, 1, symbol)
  for i, match in ipairs(matches or {}) do
    if match[2] <= col and col < match[3] then
      return i
    end
  end
end

---@param view explore_with_ai.core.view.View
---@param exp_id integer
---@param lnum integer
---@return integer?
function M.row_index(view, exp_id, lnum)
  for i, row in ipairs(view.rows) do
    if not row.folded and M.id(row) == exp_id and row.lnum == lnum then
      return i
    end
  end
end

---@param view explore_with_ai.core.view.View
---@param first integer
---@param exp_id integer
---@return integer
function M.subtree_count(view, first, exp_id)
  local count = 0
  for i = first, #view.rows do
    if not vim.list_contains(view.rows[i].path, exp_id) then
      break
    end
    count = count + 1
  end
  return count
end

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
    if
      not row.folded
      and eligible
      and (not id or M.id(row) == id)
      and (not line or row.lnum == line)
    then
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
--- A body longer than `fold_lines` (when positive) keeps its first
--- `fold_lines` rows and puts the rest behind a single folded row.
---@param view explore_with_ai.core.view.View
---@param index integer
---@param col integer
---@param exp table
---@param lines string[]
---@param indent integer
---@param fold_lines? integer
---@return explore_with_ai.core.view.View
---@return integer first
function M.insert(view, index, col, exp, lines, indent, fold_lines)
  local call = view.rows[index]
  local path = vim.list_extend(vim.list_slice(call.path), { view.next_id })
  local after = index
  while view.rows[after + 1] and #view.rows[after + 1].path > #call.path do
    after = after + 1
  end
  exp.id, exp.depth, exp.parent = view.next_id, #path, M.id(call)
  exp.call = { path = call.path, buf = call.buf, lnum = call.lnum, col = col }
  local pad = call.pad + indent
  local shown = lines
  local remaining_lines
  if fold_lines and fold_lines > 0 and #lines > fold_lines then
    shown = vim.list_slice(lines, 1, fold_lines)
    remaining_lines = vim.list_slice(lines, fold_lines + 1)
  end
  local body = M.rows(exp.buf, exp.start, shown, path, pad)
  if remaining_lines then
    local fold_start = exp.start + fold_lines
    body[#body + 1] = {
      buf = exp.buf,
      lnum = fold_start,
      path = path,
      pad = pad,
      text = ("… %d lines"):format(#remaining_lines),
      folded = {
        buf = exp.buf,
        start = fold_start,
        ["end"] = exp.start + #lines - 1,
        lines = remaining_lines,
      },
    }
  end
  body[1].header = ("┌─ [%d] %s%s  %s:%d"):format(
    exp.id,
    exp.symbol,
    exp.args or "",
    exp.file,
    exp.line
  )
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

--- Replace the folded row at `index` with the rows it hides.
---@param view explore_with_ai.core.view.View
---@param index integer
---@return explore_with_ai.core.view.View
---@return integer count
function M.unfold(view, index)
  local row = view.rows[index]
  if not row or not row.folded then
    return view, 0
  end
  local folded = row.folded
  local revealed = M.rows(folded.buf, folded.start, folded.lines, vim.list_slice(row.path), row.pad)
  if row.header and revealed[1] then
    revealed[1].header = row.header
  end
  local rows = vim.list_slice(view.rows, 1, index - 1)
  vim.list_extend(rows, revealed)
  vim.list_extend(rows, view.rows, index + 1)
  return vim.tbl_extend("force", view, { rows = rows }), #revealed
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
      if
        not row.folded
        and row.lnum == call.lnum
        and row.buf == call.buf
        and vim.deep_equal(row.path, call.path)
      then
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
    if M.id(row) == exp.id and not row.folded then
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
    if depth > 0 or row.folded then
      local pad = (" "):rep(row.pad)
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        end_col = row.folded and #row.text or nil,
        hl_group = row.folded and "Comment" or nil,
        priority = row.folded and 200 or nil,
        line_hl_group = depth > 0 and ("ExploreWithAiExp" .. math.min(depth, 5)) or nil,
        virt_text = depth > 0 and { { pad .. ("│"):rep(depth), "Comment" } } or nil,
        virt_text_pos = depth > 0 and "inline" or nil,
        virt_lines_above = row.header and true or nil,
        virt_lines = row.header and { { { pad .. row.header, "Title" } } } or nil,
      })
    end
  end
end

---@param view explore_with_ai.core.view.View
---@param call integer
---@param first integer
---@param count integer
---@param win? integer
function M.reveal(view, call, first, count, win)
  api.nvim_win_call(win or view.win, function()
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

--- Maps call-site arguments to definition parameters for expansion headers.
---@class explore_with_ai.core.args
local M = {}

local nav = require("explore_with_ai.core.nav")
local view = require("explore_with_ai.core.view")

---@class explore_with_ai.core.args.Param
---@field name string
---@field variadic boolean

local MAX_WIDTH = 30

local variadic_nodes = {
  variadic_parameter_declaration = true,
  list_splat_pattern = true,
  rest_pattern = true,
}

---@param node TSNode
---@return TSNode[]
local function named_children(node)
  local children = {}
  for child in node:iter_children() do
    if child:named() and not child:type():match("comment") then
      children[#children + 1] = child
    end
  end
  return children
end

--- Collapses whitespace and cuts the text to `MAX_WIDTH` display cells.
---@package
---@param text string
---@return string
function M._shorten(text)
  text = vim.trim((text:gsub("%s+", " ")))
  if vim.fn.strdisplaywidth(text) <= MAX_WIDTH then
    return text
  end
  local limit = MAX_WIDTH - vim.fn.strdisplaywidth("…")
  for chars = limit, 1, -1 do
    local prefix = vim.fn.strcharpart(text, 0, chars, 1)
    if vim.fn.strdisplaywidth(prefix) <= limit then
      return prefix .. "…"
    end
  end
  return "…"
end

local function is_method(node)
  local name = node:field("name")[1]
  return name ~= nil and name:type() == "method_index_expression"
end

--- Texts of the arguments of the call whose callee is at the position.
---@package
---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return string[]?
---@return boolean? method
function M._call_args(buf, line, col)
  local node = nav.node_at(buf, line, col)
  while node and not view.is_call(node) do
    node = node:parent()
  end
  if not node then
    return nil
  end
  local callee = view.callee_node(node)
  local arguments = node:field("arguments")[1]
  if not callee or not arguments or arguments:has_error() then
    return nil
  end
  local row, start = callee:start()
  if row ~= line - 1 or start ~= col then
    return nil
  end
  local args = {}
  for _, child in ipairs(named_children(arguments)) do
    if child:type() == "keyword_argument" or child:type() == "dictionary_splat" then
      return nil
    end
    args[#args + 1] = vim.treesitter.get_node_text(child, buf)
  end
  return args, is_method(node)
end

--- Parameter names of the function whose name is at the position, or nil when
--- a parameter has no name or the shape is unknown.
---@package
---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return explore_with_ai.core.args.Param[]?
---@return boolean? method
function M._params(buf, line, col)
  local node = nav.function_at_name(buf, line, col)
  if not node then
    return nil
  end
  local parameters = node:field("parameters")[1]
  if not parameters or parameters:has_error() then
    return nil
  end
  local params = {}
  for _, child in ipairs(named_children(parameters)) do
    local kind = child:type()
    if kind == "identifier" then
      params[#params + 1] = { name = vim.treesitter.get_node_text(child, buf), variadic = false }
    elseif kind == "vararg_expression" then
      params[#params + 1] = { name = "...", variadic = true }
    elseif variadic_nodes[kind] then
      local name = child:field("name")[1]
      if kind ~= "variadic_parameter_declaration" then
        name = named_children(child)[1]
      end
      if not name or name:type() ~= "identifier" then
        return nil
      end
      params[#params + 1] = { name = vim.treesitter.get_node_text(name, buf), variadic = true }
    else
      local names = child:field("name")
      if #names == 0 then
        return nil
      end
      for _, name in ipairs(names) do
        params[#params + 1] = { name = vim.treesitter.get_node_text(name, buf), variadic = false }
      end
    end
  end
  return params, is_method(node)
end

---@param label string
---@param value string
---@return string
local function pair(label, value)
  return label == value and label or label .. " = " .. value
end

--- `(param = arg, ...)`, or nil when the arguments do not match the parameters.
---@package
---@param params explore_with_ai.core.args.Param[]
---@param args string[]
---@return string?
function M._format(params, args)
  local fixed = #params
  local last = params[#params]
  if last and last.variadic then
    fixed = fixed - 1
  end
  for i = 1, fixed do
    if params[i].variadic then
      return nil
    end
  end
  if #args < fixed or (fixed == #params and #args > fixed) then
    return nil
  end
  local parts = {}
  for i = 1, fixed do
    parts[i] = pair(params[i].name, M._shorten(args[i]))
  end
  if fixed < #params and #args > fixed then
    local label = last.name:match("%.%.%.$") and last.name or last.name .. "..."
    local rest = vim.tbl_map(M._shorten, vim.list_slice(args, fixed + 1))
    parts[#parts + 1] = pair(label, table.concat(rest, ", "))
  end
  return "(" .. table.concat(parts, ", ") .. ")"
end

--- The argument part of an expansion header, or nil to keep the plain header.
---@param call_buf integer
---@param call_line integer 1-based
---@param call_col integer 0-based byte offset of the callee
---@param def_buf integer
---@param def_line integer 1-based
---@param def_col integer 0-based byte offset of the definition's name
---@return string?
function M.describe(call_buf, call_line, call_col, def_buf, def_line, def_col)
  local ok, result = pcall(function()
    local args, method = M._call_args(call_buf, call_line, call_col)
    if not args then
      return nil
    end
    local params, defined_method = M._params(def_buf, def_line, def_col)
    if not params or method ~= defined_method then
      return nil
    end
    return M._format(params, args)
  end)
  return ok and result or nil
end

return M

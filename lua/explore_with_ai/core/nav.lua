---@class explore_with_ai.core.nav
local M = {}

local errors = require("explore_with_ai.errors")

local functions = {
  function_declaration = true,
  function_definition = true,
  method_declaration = true,
  method_definition = true,
  function_item = true,
  function_expression = true,
  generator_function_declaration = true,
}

local declarations = {
  class_definition = true,
  struct_item = true,
  enum_item = true,
  trait_item = true,
  impl_item = true,
}

local function function_name(node)
  local name = node:field("name")[1]
  if name or node:type() ~= "function_definition" then
    return name
  end
  -- C and C++ wrap the name in function and pointer declarators.
  local decl = node:field("declarator")[1]
  while decl do
    local inner = decl:field("declarator")[1] or decl:field("name")[1]
    if not inner then
      return decl
    end
    decl = inner
  end
end

---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return TSNode?
function M.node_at(buf, line, col)
  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok or not parser then
    return nil
  end
  -- Highlighting may be off, so there may be no current tree.
  local parsed, trees = pcall(parser.parse, parser)
  local tree = parsed and trees and trees[1]
  if not tree then
    return nil
  end
  return tree:root():named_descendant_for_range(line - 1, col, line - 1, col)
end

local function enclosing(buf, line, col)
  local node = M.node_at(buf, line, col)
  while node do
    if functions[node:type()] then
      local name = function_name(node)
      if name then
        return node, name
      end
    end
    local parent = node:parent()
    if declarations[node:type()] then
      return node
    end
    if node:type() == "variable_declarator" then
      local value = node:field("value")[1]
      if value and value:type() == "arrow_function" then
        return parent, node:field("name")[1]
      end
    end
    if parent and not parent:parent() and node:type():match("_declaration$") then
      return node
    end
    node = parent
  end
  return nil
end

--- Neovim knows a file by its inode, so this also finds it under another name (a
--- symlink or a hard link). Not bufnr(): it matches names as patterns.
---@param path string
---@return integer?
function M.loaded_buffer(path)
  if vim.fn.bufloaded(path) == 1 then
    return vim.fn.bufadd(path) -- returns the existing buffer
  end
end

---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return string?
function M.enclosing_function(buf, line, col)
  local _, name = enclosing(buf, line, col)
  if name then
    return vim.treesitter.get_node_text(name, buf)
  end
end

---@param buf integer
---@param line integer
---@param col integer
---@return integer first
---@return integer last
function M.function_range(buf, line, col)
  local node = enclosing(buf, line, col)
  if node then
    local first, _, last, end_col = node:range()
    return first + 1, end_col == 0 and last or last + 1
  end
  return math.max(1, line - 15), math.min(vim.api.nvim_buf_line_count(buf), line + 15)
end

--- Only accept a definition when the position is inside its name.
---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return TSNode?
function M.function_at_name(buf, line, col)
  local node, name = enclosing(buf, line, col)
  if name and vim.treesitter.is_in_node_range(name, line - 1, col) then
    return node
  end
end

---@param buf integer
---@param line integer
---@param col integer 0-based byte offset
---@return integer? first
---@return integer? last
function M.function_body(buf, line, col)
  local node = M.function_at_name(buf, line, col)
  if not node then
    return nil
  end
  local body = node:field("body")[1]
  local first, _, last = node:range()
  if first == last and (body or vim.bo[buf].filetype == "lua") then
    return first + 1, first + 1
  end
  if not body then
    return nil
  end
  local start, _, finish = body:range()
  -- Lua's block excludes its delimiters.
  if vim.bo[buf].filetype == "lua" then
    return start + 1, finish + 1
  end
  if start + 1 < finish then
    return start + 2, finish
  end
end

---@param source integer|string[] buffer or file contents
---@param ranges table[]
---@param symbol string
---@param occurrence integer
---@return integer[]? match
---@return integer found
function M.find_symbol(source, ranges, symbol, occurrence)
  local focus = require("explore_with_ai.core.focus")
  local found, seen = 0, {}
  for index, range in ipairs(ranges) do
    local first, last = range.start, range["end"] or range.start
    local lines = type(source) == "number"
        and vim.api.nvim_buf_get_lines(source, first - 1, last, false)
      or vim.list_slice(source, first, last)
    local matches = focus.find_symbol(lines, first, symbol)
    for _, match in ipairs(matches or {}) do
      local row = match[1]
      -- Count all matches on a line only in the first range that covers it.
      if not seen[row] or seen[row] == index then
        seen[row] = index
        found = found + 1
        if found == occurrence then
          return match, found
        end
      end
    end
  end
  return nil, found
end

local function request(buf, line, col, method, timeout_ms)
  local client
  for _, candidate in ipairs(vim.lsp.get_clients({ bufnr = buf, method = method })) do
    if not client or candidate.id < client.id then
      client = candidate
    end
  end
  if not client then
    errors.raise("NO_LSP", "No attached client supports " .. method)
  end
  local encoding = client.offset_encoding
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, true)[1]
  local params = {
    textDocument = { uri = vim.uri_from_bufnr(buf) },
    position = { line = line - 1, character = vim.str_utfindex(text, encoding, col) },
  }
  if method == "textDocument/references" then
    params.context = { includeDeclaration = false }
  end
  local response, reason = client:request_sync(method, params, timeout_ms, buf)
  if not response then
    if reason == "timeout" then
      if client:is_stopped() then
        errors.raise("INTERNAL", method .. ": LSP client stopped")
      end
      errors.raise("LSP_TIMEOUT", method .. " timed out")
    end
    errors.raise("INTERNAL", method .. ": " .. (reason or "LSP client stopped"))
  end
  if response.err then
    errors.raise("INTERNAL", method .. ": " .. response.err.message)
  end
  return response.result, encoding
end

---@param path string
---@return boolean
function M.readable(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "file" and vim.fn.filereadable(path) == 1
end

---@param path string
---@return string[]?
function M.file_lines(path)
  local file = M.readable(path) and io.open(path, "rb")
  local bytes = file and file:read("*a")
  if file then
    file:close()
  end
  return bytes and require("explore_with_ai.core.text").lines(bytes) or nil
end

---@class explore_with_ai.core.nav.Location
---@field path string
---@field line integer
---@field col integer

local function locations(result)
  local items, seen = {}, {}
  if not result or result == vim.NIL then
    return items
  end
  for _, loc in ipairs(result.uri and { result } or result) do
    local uri = loc.uri or loc.targetUri
    if vim.startswith(uri, "file://") then
      local path = vim.uri_to_fname(uri)
      local start = (loc.targetSelectionRange or loc.range).start
      local line = start.line + 1
      local key = path .. ":" .. line .. ":" .. start.character
      if not seen[key] then
        seen[key] = true
        local item = { path = path, line = line, col = start.character }
        items[#items + 1] = item
      end
    end
  end
  return items
end

local function read_locations(items, encoding)
  local grouped, texts = {}, {}
  for _, item in ipairs(items) do
    grouped[item.path] = grouped[item.path] or {}
    table.insert(grouped[item.path], item)
  end
  -- Convert columns one file at a time without opening buffers or retaining whole files.
  for path, group in pairs(grouped) do
    local buf = M.loaded_buffer(path)
    local lines = not buf and M.file_lines(path) or {}
    for _, item in ipairs(group) do
      local line = item.line
      local text = buf and vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1]
        or lines[line]
        or ""
      item.col = vim.str_byteindex(text, encoding, item.col, false)
      texts[item] = require("explore_with_ai.core.text").utf8(text)
    end
  end
  return texts
end

---@param buf integer
---@param line integer
---@param col integer
---@param timeout_ms integer
---@return explore_with_ai.core.nav.Location[]
---@return table<explore_with_ai.core.nav.Location, string> texts
function M.definition(buf, line, col, timeout_ms)
  local result, encoding = request(buf, line, col, "textDocument/definition", timeout_ms)
  local items = locations(result)
  return items, read_locations(items, encoding)
end

---@param buf integer
---@param line integer
---@param col integer
---@param timeout_ms integer
---@param display? fun(path: string): string
---@return explore_with_ai.core.nav.Location[]
---@return table<explore_with_ai.core.nav.Location, string> texts
---@return integer total
function M.references(buf, line, col, timeout_ms, display)
  local result, encoding = request(buf, line, col, "textDocument/references", timeout_ms)
  local items = locations(result)
  local names = {}
  for _, item in ipairs(items) do
    names[item.path] = names[item.path] or (display and display(item.path) or item.path)
  end
  table.sort(items, function(a, b)
    if names[a.path] == names[b.path] then
      return a.line < b.line
    end
    return names[a.path] < names[b.path]
  end)
  local kept = vim.list_slice(items, 1, 100)
  return kept, read_locations(kept, encoding), #items
end

return M

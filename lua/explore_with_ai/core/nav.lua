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

local function enclosing(buf, line, col)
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
  local node = tree:root():named_descendant_for_range(line - 1, col, line - 1, col)
  while node do
    if functions[node:type()] then
      local name = node:field("name")[1]
      if name then
        return node, name
      end
    end
    local parent = node:parent()
    if parent and not parent:parent() and node:type():match("_declaration$") then
      return node
    end
    node = parent
  end
  return nil
end

-- bufnr() matches names as patterns, so it can return another file.
---@param path string
---@return integer?
function M.loaded_buffer(path)
  local bufs = vim.tbl_filter(vim.api.nvim_buf_is_loaded, vim.api.nvim_list_bufs())
  for _, buf in ipairs(bufs) do
    if vim.api.nvim_buf_get_name(buf) == path then
      return buf
    end
  end
  -- Neovim uses one buffer per file, whatever the name: a symlink or a hard link.
  local function identity(name)
    local stat = vim.uv.fs_stat(name)
    return stat and stat.dev .. ":" .. stat.ino or vim.fn.resolve(name)
  end
  local wanted = identity(path)
  for _, buf in ipairs(bufs) do
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= "" and identity(name) == wanted then
      return buf
    end
  end
  return nil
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

---@param source integer|string[] buffer or file contents
---@param ranges table[]
---@param symbol string
---@param occurrence integer
---@return integer[]? match
---@return integer found
function M.find_symbol(source, ranges, symbol, occurrence)
  local focus = require("explore_with_ai.core.focus")
  local found = 0
  for _, range in ipairs(ranges) do
    local first, last = range.start, range["end"] or range.start
    local lines = type(source) == "number"
        and vim.api.nvim_buf_get_lines(source, first - 1, last, false)
      or vim.list_slice(source, first, last)
    local matches, count = focus.find_symbol(lines, first, symbol, occurrence - found)
    found = found + count
    if matches then
      return matches[1], found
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
  if M.readable(path) then
    local ok, lines = pcall(vim.fn.readfile, path)
    if ok then
      return lines
    end
  end
end

---@class explore_with_ai.core.nav.Location
---@field path string
---@field line integer
---@field col integer

local function locations(result, encoding)
  local items, texts, grouped, seen = {}, {}, {}, {}
  if not result or result == vim.NIL then
    return items, texts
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
        grouped[path] = grouped[path] or {}
        table.insert(grouped[path], item)
      end
    end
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
      texts[item] = text
    end
  end
  return items, texts
end

---@param buf integer
---@param line integer
---@param col integer
---@param timeout_ms integer
---@return explore_with_ai.core.nav.Location[]
---@return table<explore_with_ai.core.nav.Location, string> texts
function M.definition(buf, line, col, timeout_ms)
  return locations(request(buf, line, col, "textDocument/definition", timeout_ms))
end

---@param buf integer
---@param line integer
---@param col integer
---@param timeout_ms integer
---@return explore_with_ai.core.nav.Location[]
---@return table<explore_with_ai.core.nav.Location, string> texts
function M.references(buf, line, col, timeout_ms)
  return locations(request(buf, line, col, "textDocument/references", timeout_ms))
end

return M

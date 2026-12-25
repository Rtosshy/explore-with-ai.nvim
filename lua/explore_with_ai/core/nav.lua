---@class explore_with_ai.core.nav
local M = {}

local functions = {
  function_declaration = true,
  function_definition = true,
  method_declaration = true,
  method_definition = true,
  function_item = true,
  function_expression = true,
  generator_function_declaration = true,
}

---@param buf integer
---@param line integer 1-based
---@param col integer 0-based byte offset
---@return string?
function M.enclosing_function(buf, line, col)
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
        return vim.treesitter.get_node_text(name, buf)
      end
    end
    node = node:parent()
  end
  return nil
end

return M

--- Determines whether a definition path belongs to the user's project.
---@class explore_with_ai.core.scope
---@field DEFAULT_EXCLUDE string[]
local M = {}

M.DEFAULT_EXCLUDE = { "vendor", "node_modules", ".git" }

--- Resolves symlinks for `path`, walking up to the nearest existing ancestor
--- when `path` is not on disk yet.
---@param path string
---@return string
function M.resolve(path)
  local real = vim.uv.fs_realpath(path)
  if real then
    return vim.fs.normalize(real, { expand_env = false })
  end
  local norm = vim.fs.normalize(path, { expand_env = false })
  local parts = {}
  local cur = norm
  while true do
    local found = vim.uv.fs_realpath(cur)
    if found then
      found = vim.fs.normalize(found, { expand_env = false })
      if #parts == 0 then
        return found
      end
      return vim.fs.joinpath(found, table.concat(parts, "/"))
    end
    local parent = vim.fs.dirname(cur)
    if not parent or parent == cur then
      return norm
    end
    table.insert(parts, 1, vim.fs.basename(cur))
    cur = parent
  end
end

--- Returns the project root for `buf`: the first attached LSP client's
--- `root_dir` (by client ID), falling back to Neovim's global cwd.
---@param buf integer
---@return string
function M.project_root(buf)
  local best
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    if
      type(client.root_dir) == "string"
      and client.root_dir ~= ""
      and (not best or client.id < best.id)
    then
      best = client
    end
  end
  return best and best.root_dir or vim.fn.getcwd(-1, -1)
end

--- Reports whether `path` is strictly inside `root` after resolving symlinks,
--- and none of its path segments relative to `root` matches `exclude_dirs`.
---@param path string
---@param root string
---@param exclude_dirs? string[]
---@return boolean
function M.is_in_project(path, root, exclude_dirs)
  if type(path) ~= "string" or path == "" or type(root) ~= "string" or root == "" then
    return false
  end
  local resolved_path = M.resolve(path)
  local resolved_root = M.resolve(root)
  if resolved_path == resolved_root then
    return false
  end
  local prefix = resolved_root == "/" and "/" or (resolved_root .. "/")
  if not vim.startswith(resolved_path, prefix) then
    return false
  end
  local skip = {}
  for _, name in ipairs(exclude_dirs or M.DEFAULT_EXCLUDE) do
    local clean = type(name) == "string" and name:gsub("/+$", "") or ""
    if clean ~= "" then
      skip[clean] = true
    end
  end
  local rel = resolved_path:sub(#prefix + 1)
  for segment in rel:gmatch("[^/]+") do
    if skip[segment] then
      return false
    end
  end
  return true
end

return M

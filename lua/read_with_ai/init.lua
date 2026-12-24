--- read-with-ai.nvim
--- Lets an AI drive a running Neovim to explain code while reading it.
--- See docs/spec/ for the specification.
---@class read_with_ai
---@field version string
---@field config read_with_ai.Config
local M = {}

M.version = "0.0.0-dev"

---@class read_with_ai.Config
local defaults = {}

M.config = vim.deepcopy(defaults)

---@param opts? read_with_ai.Config
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  require("read_with_ai.core.registry").start()
end

return M

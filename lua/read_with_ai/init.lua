--- read-with-ai.nvim
--- AI が起動中の Neovim を操作しながらコードリーディングを解説するためのプラグイン。
--- 仕様は docs/spec/ を参照。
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
end

return M

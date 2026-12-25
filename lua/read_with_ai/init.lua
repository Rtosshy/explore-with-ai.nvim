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

--- Refresh the colours on background changes even without a colorscheme,
--- when changing 'background' does not fire ColorScheme.
local function setup_highlights()
  local focus = require("read_with_ai.core.focus")
  focus.define_highlights()
  local group = vim.api.nvim_create_augroup("read_with_ai_highlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = focus.define_highlights })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "background",
    callback = focus.define_highlights,
  })
end

---@param opts? read_with_ai.Config
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  setup_highlights()
  require("read_with_ai.core.registry").start()
end

return M

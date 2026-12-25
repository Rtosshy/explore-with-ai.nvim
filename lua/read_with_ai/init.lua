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

--- Defines the highlight groups now and again after every :colorscheme, which
--- clears them and changes the colours they are computed from.
local function setup_highlights()
  local focus = require("read_with_ai.core.focus")
  focus.define_highlights()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("read_with_ai_highlights", { clear = true }),
    callback = function()
      focus.define_highlights()
    end,
  })
end

---@param opts? read_with_ai.Config
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  setup_highlights()
  require("read_with_ai.core.registry").start()
end

return M

--- explore-with-ai.nvim
--- Lets an AI drive a running Neovim to explain code while reading it.
--- See docs/spec/ for the specification.
---@class explore_with_ai
---@field version string
---@field config explore_with_ai.Config
local M = {}

M.version = "0.0.0-dev"

---@class explore_with_ai.Config
---@field lsp_timeout_ms? integer
---@field keymaps? explore_with_ai.Keymaps|false false defines none of them
local defaults = {
  lsp_timeout_ms = 5000,
  ---@class explore_with_ai.Keymaps
  ---@field toggle_annotations? string|false
  ---@field clear? string|false
  keymaps = {
    toggle_annotations = "<leader>ah",
    clear = "<leader>ac",
  },
}

M.config = vim.deepcopy(defaults)

--- Refresh the colours on background changes even without a colorscheme,
--- when changing 'background' does not fire ColorScheme.
local function setup_highlights()
  local function define()
    require("explore_with_ai.core.focus").define_highlights()
    require("explore_with_ai.core.annot").define_highlights()
  end
  define()
  local group = vim.api.nvim_create_augroup("explore_with_ai_highlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = define })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "background",
    callback = define,
  })
end

--- Neovim does not wrap virtual lines, so their width has to follow the window.
local function setup_redraw()
  local group = vim.api.nvim_create_augroup("explore_with_ai_annotations", { clear = true })
  local function redraw(buf)
    local ok, err = pcall(require("explore_with_ai.api").redraw_annotations, buf)
    if not ok then
      vim.notify_once("explore-with-ai: annotations: " .. tostring(err), vim.log.levels.WARN)
    end
  end
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      redraw()
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(args)
      redraw(args.buf)
    end,
  })
end

local actions = {
  toggle_annotations = {
    desc = "Hide or show AI annotations",
    run = function()
      local hidden = require("explore_with_ai.api").toggle_annotations()
      vim.notify("explore-with-ai: annotations " .. (hidden and "hidden" or "shown"))
    end,
  },
  clear = {
    desc = "Clear AI annotations and highlights",
    run = function()
      require("explore_with_ai.api").clear({})
    end,
  },
}

---@param configured explore_with_ai.Keymaps|false
---@param chosen table the keymaps the user passed to setup()
local function setup_keymaps(configured, chosen)
  for name, action in pairs(actions) do
    local lhs = configured and configured[name]
    -- A default must not replace a mapping of the user.
    if lhs and (chosen[name] or vim.fn.maparg(lhs, "n") == "") then
      vim.keymap.set("n", lhs, action.run, { desc = action.desc })
    end
  end
end

---@param opts? explore_with_ai.Config
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  setup_highlights()
  setup_redraw()
  setup_keymaps(M.config.keymaps, opts and opts.keymaps or {})
  require("explore_with_ai.core.registry").start()
end

return M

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
---@field view? explore_with_ai.ViewConfig
local defaults = {
  lsp_timeout_ms = 5000,
  ---@class explore_with_ai.Keymaps
  ---@field toggle_annotations? string|false
  ---@field clear? string|false
  ---@field expand? string|false
  keymaps = {
    toggle_annotations = "<leader>ah",
    clear = "<leader>ac",
    expand = "<leader>ae",
  },
  ---@class explore_with_ai.ViewConfig
  ---@field exclude_dirs? string[]
  ---@field fold_lines? integer
  view = {
    exclude_dirs = { "vendor", "node_modules", ".git" },
    fold_lines = 30,
  },
}

M.config = vim.deepcopy(defaults)

--- Refresh the colours on background changes even without a colorscheme,
--- when changing 'background' does not fire ColorScheme.
local function setup_highlights()
  local function define()
    require("explore_with_ai.core.focus").define_highlights()
    require("explore_with_ai.core.annot").define_highlights()
    local bg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg
    local cursor = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
    for depth = 1, 5 do
      local group = "ExploreWithAiExp" .. depth
      local style = { link = "CursorLine" }
      if bg then
        local color = 0
        local target = vim.o.background == "dark" and 255 or 0
        for _, factor in ipairs({ 65536, 256, 1 }) do
          local c = math.floor(bg / factor) % 256
          color = color + math.floor(c + (target - c) * depth * 0.05 + 0.5) * factor
        end
        style = { bg = color, ctermbg = cursor.ctermbg }
      end
      vim.api.nvim_set_hl(0, group .. "Auto", style)
      vim.api.nvim_set_hl(0, group, { default = true, link = group .. "Auto" })
    end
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

--- RPC users may never call setup().
---@param buf integer
function M.setup_view(buf)
  setup_highlights()
  -- A replacement and its predecessor coexist until the new split is ready.
  local group = vim.api.nvim_create_augroup("explore_with_ai_view", { clear = false })
  vim.api.nvim_clear_autocmds({ group = group, buffer = buf })
  vim.api.nvim_create_autocmd("BufReadCmd", {
    nested = true, -- Allow Syntax handlers to restore legacy highlighting.
    group = group,
    buffer = buf,
    callback = function()
      require("explore_with_ai.view_api").reload(buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      require("explore_with_ai.api").forget_view(buf)
    end,
  })
end

--- Draws annotations again when their lines or the room for them changed.
--- Neovim has no event for a sign column that appears, so check on redraw.
local function setup_redraw()
  local state = require("explore_with_ai.state")
  local pending = {}
  local function redraw(buf)
    if pending[buf] then
      return
    end
    pending[buf] = true
    -- Extmarks cannot change during a redraw. BufWinEnter needs the delay too:
    -- Neovim resets 'topfill' after it.
    vim.schedule(function()
      pending[buf] = nil
      local ok, err = pcall(require("explore_with_ai.api").redraw_annotations, buf)
      if not ok then
        state.drawn[buf] = nil -- or every redraw would try again
        vim.notify_once("explore-with-ai: annotations: " .. tostring(err), vim.log.levels.WARN)
      end
    end)
  end
  vim.api.nvim_set_decoration_provider(
    vim.api.nvim_create_namespace("explore_with_ai_annot_redraw"),
    {
      -- Not on_win: a sign column that appears is known only after the redraw.
      on_end = function()
        for buf in pairs(state.drawn) do
          if require("explore_with_ai.api").annotations_are_stale(buf) then
            redraw(buf)
          end
        end
      end,
    }
  )
  local group = vim.api.nvim_create_augroup("explore_with_ai_annotations", { clear = true })
  -- Neovim leaves virtual lines above line 1 hidden after a jump to the top.
  -- Only on arrival: the user can still scroll them away.
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      for key, change in pairs(vim.v.event) do
        local win = tonumber(key)
        if win and change.topline < 0 and vim.api.nvim_win_is_valid(win) then
          local drawn = state.drawn[vim.api.nvim_win_get_buf(win)]
          if drawn and (drawn.above_first or 0) > 0 then
            require("explore_with_ai.core.annot").show_above_first_line(win)
          end
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(args)
      if state.drawn[args.buf] then
        state.drawn[args.buf] = {}
        redraw(args.buf)
      end
    end,
  })
end

local function expand(opts)
  require("explore_with_ai.view_api").expand(opts and opts.bang)
end

local actions = {
  expand = { desc = "Expand the call under the cursor in a vertical split", run = expand },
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

--- Removes the mappings of an earlier setup(), unless the user replaced them.
---@param configured explore_with_ai.Keymaps|false
local function remove_keymaps(configured)
  for name, action in pairs(actions) do
    local lhs = configured and configured[name]
    if lhs and vim.fn.maparg(lhs, "n", false, true).callback == action.run then
      vim.keymap.del("n", lhs)
    end
  end
end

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
  remove_keymaps(M.config.keymaps)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  setup_highlights()
  setup_redraw()
  setup_keymaps(M.config.keymaps, opts and opts.keymaps or {})
  vim.api.nvim_create_user_command(
    "EwaiExpand",
    expand,
    { bang = true, desc = actions.expand.desc }
  )
  require("explore_with_ai.core.registry").start()
end

return M

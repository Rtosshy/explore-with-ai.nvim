-- Init file for Lua tests, used both by the test runner and by the child
-- Neovim processes that tests start:
--
--   nvim --headless --noplugin -u tests/minimal_init.lua -c "lua MiniTest.run()"
--
-- runtimepath is rebuilt from scratch: some nvim setups keep config and
-- plugin directories on it even with --clean (e.g. config under
-- XDG_CONFIG_DIRS), and tests must not load any of them.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local mini_test = vim.env.EXPLORE_WITH_AI_MINI_TEST
if mini_test == nil or mini_test == "" then
  io.stderr:write("EXPLORE_WITH_AI_MINI_TEST is not set; run the tests inside `nix develop`\n")
  vim.cmd("cquit 1")
end

-- Keep only Neovim's own runtime and its bundled parsers (lib/nvim).
local builtin = vim.tbl_filter(function(path)
  return path == vim.env.VIMRUNTIME or path:match("/lib/nvim$") ~= nil
end, vim.opt.runtimepath:get())

vim.opt.runtimepath = vim.list_extend({ root, mini_test }, builtin)
-- Neovim loads its own netrw from here. Without it, startup reports an error,
-- and quitting after an error takes a second.
vim.opt.packpath = vim.env.VIMRUNTIME

-- Point stdpath("state") at a fresh directory so tests never touch the real
-- registry files (the registry writes there from setup()).
vim.env.XDG_STATE_HOME = vim.fn.tempname()

require("mini.test").setup()

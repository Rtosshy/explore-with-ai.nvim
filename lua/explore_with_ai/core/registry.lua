--- Publishes this Neovim's RPC socket so the MCP server can find it.
---
--- Every running Neovim keeps its own file
---   stdpath("state")/explore-with-ai/servers/<pid>.json
--- of the form
---   { "socket": "...", "pid": 123, "cwd": "...", "updated_at": 1766150000 }
---
--- Each process writes and deletes only its own file and never reads the
--- others', so processes cannot overwrite each other's entries. The file is
--- swapped in with a rename, so readers never see a half-written file.
--- Files left behind by a crashed Neovim are not cleaned up here: the MCP
--- server ignores files whose pid is not alive.
---@class explore_with_ai.core.registry
local M = {}

---@class explore_with_ai.core.registry.Entry
---@field socket string
---@field pid integer
---@field cwd string
---@field updated_at integer Unix time in seconds of the last write (VimEnter, UIEnter, DirChanged or FocusGained).

local augroup_name = "explore_with_ai_registry"

--- The directory that holds one file per running Neovim.
---@return string
function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "explore-with-ai", "servers")
end

--- This process's file.
---@return string
function M.path()
  return vim.fs.joinpath(M.dir(), ("%d.json"):format(vim.fn.getpid()))
end

-- Functions starting with "_" are internal (---@package): exposed only so that
-- each step can be unit-tested on its own. Nothing outside this module calls
-- them.

--- This process's entry. cwd is the global one (:cd), not the current
--- window's: :lcd / :tcd would otherwise change it depending on which window
--- happens to be current when an event fires.
---@package
---@param socket string
---@return explore_with_ai.core.registry.Entry
function M._entry(socket)
  return {
    socket = socket,
    pid = vim.fn.getpid(),
    cwd = vim.fn.getcwd(-1, -1),
    updated_at = os.time(),
  }
end

--- Writes entry to path through a temporary file and a rename, so readers
--- never see a half-written file.
---@package
---@param path string
---@param entry explore_with_ai.core.registry.Entry
function M._write(path, entry)
  -- Encode before opening, so a failure here leaves no temporary file.
  local text = vim.json.encode(entry)
  -- mkdir raises E739 itself, naming the directory and the reason.
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local tmp = path .. ".tmp"
  local f = assert(io.open(tmp, "w"))
  -- A failed write or close (e.g. a full disk) must not replace the file
  -- with a partial one.
  local written, write_err = f:write(text)
  local closed, close_err = f:close()
  if not written or not closed then
    os.remove(tmp)
    error(("writing %s: %s"):format(tmp, write_err or close_err))
  end
  local renamed, rename_err = vim.uv.fs_rename(tmp, path)
  if not renamed then
    os.remove(tmp)
    error(("renaming %s to %s: %s"):format(tmp, path, rename_err))
  end
end

--- Whether a UI (TUI or GUI) is attached. A Neovim without one (headless,
--- `--embed` before attaching) is not something the user reads code in.
---@package
---@return boolean
function M._has_ui()
  return #vim.api.nvim_list_uis() > 0
end

--- Writes or refreshes this process's file. When Neovim has no RPC socket
--- (e.g. started with --listen "", or after serverstop()), nothing could
--- connect to it, so its file is removed instead of left pointing at a
--- socket that is gone. The same goes for a Neovim with no UI attached.
function M.register()
  local socket = vim.v.servername
  if socket == "" or not M._has_ui() then
    M.unregister()
    return
  end
  M._write(M.path(), M._entry(socket))
end

--- Removes this process's file. A file that is already gone is fine.
function M.unregister()
  local ok, err, name = vim.uv.fs_unlink(M.path())
  if not ok and name ~= "ENOENT" then
    error(("removing %s: %s"):format(M.path(), err))
  end
end

--- Runs fn and reports a failure as a warning: the registry must never break
--- the editor (e.g. a read-only state directory). The same failure is
--- reported only once, not on every FocusGained; notify_once remembers what
--- it has shown, so this module keeps no state of its own.
---@package
---@param fn fun()
function M._guarded(fn)
  local ok, err = pcall(fn)
  if not ok then
    vim.notify_once("explore-with-ai: registry: " .. tostring(err), vim.log.levels.WARN)
  end
end

--- Keeps this process's file up to date until Neovim exits. Safe to call
--- more than once. When called after startup (e.g. a lazy-loaded setup()),
--- the file is written right away instead of waiting for VimEnter.
function M.start()
  local group = vim.api.nvim_create_augroup(augroup_name, { clear = true })
  -- UIEnter: a UI attached after startup (e.g. nvim --listen, then a GUI).
  vim.api.nvim_create_autocmd({ "VimEnter", "UIEnter", "FocusGained" }, {
    group = group,
    callback = function()
      M._guarded(M.register)
    end,
  })
  -- The entry holds the global cwd, so only :cd ("global") and 'autochdir'
  -- ("auto") matter; :lcd / :tcd do not change it. Match on the pattern, not
  -- on v:event.scope: 'autochdir' fires with scope "window" even though it
  -- changes the global cwd.
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    pattern = { "global", "auto" },
    callback = function()
      M._guarded(M.register)
    end,
  })
  -- Removes the file once the last UI has left. While another UI remains the
  -- file is left as it is: leaving is not use, so updated_at must not move.
  -- The leaving UI is already gone from nvim_list_uis() when UILeave fires.
  vim.api.nvim_create_autocmd("UILeave", {
    group = group,
    callback = function()
      if not M._has_ui() then
        M._guarded(M.unregister)
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M._guarded(M.unregister)
    end,
  })
  if vim.v.vim_did_enter == 1 then
    M._guarded(M.register)
  end
end

return M

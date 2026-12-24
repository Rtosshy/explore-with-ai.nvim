--- Publishes this Neovim's RPC socket so the MCP server can find it.
---
--- Every running Neovim keeps one entry in
---   stdpath("state")/read-with-ai/servers.json
--- of the form
---   { "servers": [ { "socket": "...", "pid": 123, "cwd": "...", "updated_at": 1766150000 } ] }
---
--- Several Neovim processes share the file. Each write re-reads it, replaces
--- only this process's entry and swaps the file in with a rename, so readers
--- never see a half-written file. There is no lock: a concurrent write may
--- drop another process's update, which that process repeats on its next
--- VimEnter / DirChanged / FocusGained.
---@class read_with_ai.core.registry
local M = {}

---@class read_with_ai.core.registry.Entry
---@field socket string
---@field pid integer
---@field cwd string
---@field updated_at integer Unix time in seconds of the last write (VimEnter, DirChanged or FocusGained).

local augroup_name = "read_with_ai_registry"

---@return string
function M.path()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "read-with-ai", "servers.json")
end

-- Functions starting with "_" are internal (---@package): exposed only so that
-- each step can be unit-tested on its own. Nothing outside this module calls
-- them.

--- Whether a process with this pid exists. EPERM means it exists but belongs
--- to another user, so only ESRCH counts as gone.
---
--- pid must be a positive integer: kill(0, 0) and kill(-1, 0) address
--- process groups and succeed, so a corrupt entry would never go away.
---@package
---@param pid number
---@return boolean
function M._alive(pid)
  if pid <= 0 or pid ~= math.floor(pid) then
    return false
  end
  -- On failure uv.kill returns nil, a message ("ESRCH: no such process")
  -- and the bare error name ("ESRCH"); compare the name.
  local ok, _, name = vim.uv.kill(pid, 0)
  return ok ~= nil or name ~= "ESRCH"
end

--- Parses the contents of servers.json into entries. Text that is not JSON
--- or not of the form { "servers": [...] } parses as empty, and entries
--- that are not tables with a numeric pid are dropped, so one bad write
--- never blocks the registry for good.
---@package
---@param text string
---@return read_with_ai.core.registry.Entry[]
function M._decode(text)
  local ok, decoded = pcall(vim.json.decode, text)
  if not ok or type(decoded) ~= "table" or not vim.islist(decoded.servers) then
    return {}
  end
  return vim.tbl_filter(function(e)
    return type(e) == "table" and type(e.pid) == "number"
  end, decoded.servers)
end

--- Keeps the entries of other processes that are still alive.
---@package
---@param entries read_with_ai.core.registry.Entry[]
---@param self_pid integer
---@return read_with_ai.core.registry.Entry[]
function M._others(entries, self_pid)
  return vim.tbl_filter(function(e)
    return e.pid ~= self_pid and M._alive(e.pid)
  end, entries)
end

--- Reads the live entries of other processes from path. A missing file
--- reads as empty.
---@package
---@param path string
---@return read_with_ai.core.registry.Entry[]
function M._read_others(path)
  local f = io.open(path, "r")
  if f == nil then
    return {}
  end
  local text = f:read("*a")
  f:close()
  return M._others(M._decode(text), vim.fn.getpid())
end

--- This process's entry. cwd is the global one (:cd), not the current
--- window's: :lcd / :tcd would otherwise change it depending on which window
--- happens to be current when an event fires.
---@package
---@param socket string
---@return read_with_ai.core.registry.Entry
function M._entry(socket)
  return {
    socket = socket,
    pid = vim.fn.getpid(),
    cwd = vim.fn.getcwd(-1, -1),
    updated_at = os.time(),
  }
end

--- Writes servers to path through a temporary file and a rename, so readers
--- never see a half-written file.
---@package
---@param path string
---@param servers read_with_ai.core.registry.Entry[]
function M._write(path, servers)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local tmp = ("%s.%d.tmp"):format(path, vim.fn.getpid())
  local f = assert(io.open(tmp, "w"))
  -- A failed write or close (e.g. a full disk) must not replace servers.json
  -- with a partial file.
  local written, write_err = f:write(vim.json.encode({ servers = servers }))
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

--- Writes or refreshes this process's entry. Does nothing when Neovim has
--- no RPC socket (e.g. started with --listen ""), since nothing could
--- connect to it.
function M.register()
  local socket = vim.v.servername
  if socket == "" then
    return
  end
  local path = M.path()
  local servers = M._read_others(path)
  table.insert(servers, M._entry(socket))
  M._write(path, servers)
end

--- Removes this process's entry. Does nothing when the file does not exist.
function M.unregister()
  local path = M.path()
  if vim.uv.fs_stat(path) == nil then
    return
  end
  M._write(path, M._read_others(path))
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
    vim.notify_once("read-with-ai: servers.json: " .. tostring(err), vim.log.levels.WARN)
  end
end

--- Keeps this process's entry up to date until Neovim exits. Safe to call
--- more than once. When called after startup (e.g. a lazy-loaded setup()),
--- the entry is written right away instead of waiting for VimEnter.
function M.start()
  local group = vim.api.nvim_create_augroup(augroup_name, { clear = true })
  vim.api.nvim_create_autocmd({ "VimEnter", "FocusGained" }, {
    group = group,
    callback = function()
      M._guarded(M.register)
    end,
  })
  -- The entry holds the global cwd, so only a change of it matters: skip
  -- :lcd / :tcd. Checking the scope rather than the pattern ("global") also
  -- covers 'autochdir', whose pattern is "auto".
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      if vim.v.event.scope == "global" then
        M._guarded(M.register)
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

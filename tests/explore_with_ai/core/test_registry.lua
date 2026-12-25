---@diagnostic disable: invisible
-- Tests for lua/explore_with_ai/core/registry.lua. tests/minimal_init.lua
-- points stdpath("state") at a fresh temporary directory for each child.
--
-- Each internal step (registry._*) has its own unit tests, so a failure points
-- at one small function. register() / unregister() / start() tests check only
-- what they add on top of those steps.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local function child_pid()
  return child.lua_get("vim.fn.getpid()")
end

-- The decoded contents of this child's file, or nil if there is no file.
local function own_file()
  return child.lua([[
    local f = io.open(registry.path(), "r")
    if f == nil then return vim.NIL end
    local text = f:read("*a")
    f:close()
    return vim.json.decode(text)
  ]])
end

local function files_in_dir()
  return child.lua_get("vim.fn.readdir(registry.dir())")
end

local function entry()
  return { socket = "/tmp/me.sock", pid = 1, cwd = "/me", updated_at = 1 }
end

-- Attaches a real UI to the child: a TUI client (nvim --remote-ui) in a pty,
-- connected to the child's own socket. Waits until the UI is counted and
-- returns its job id. NVIM="" lets the client attach although it is started
-- from inside the Neovim it connects to.
local function attach_ui()
  return child.lua([[
    local n = #vim.api.nvim_list_uis()
    local job = vim.fn.jobstart(
      { vim.v.progpath, "--clean", "--server", vim.v.servername, "--remote-ui" },
      { pty = true, env = { NVIM = "" } }
    )
    assert(vim.wait(5000, function() return #vim.api.nvim_list_uis() == n + 1 end), "UI did not attach")
    return job
  ]])
end

-- Stops a UI client started by attach_ui and waits until it is gone.
local function detach_ui(job)
  child.lua(
    [[
    local n = #vim.api.nvim_list_uis()
    vim.fn.jobstop(...)
    assert(vim.wait(5000, function() return #vim.api.nvim_list_uis() == n - 1 end), "UI did not detach")
  ]],
    { job }
  )
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      -- The child has no UI attached, so _has_ui() is replaced by a switch
      -- (_G.has_ui) that the tests turn off when they need "no UI".
      child.lua([[
        registry = require("explore_with_ai.core.registry")
        real_has_ui = registry._has_ui
        _G.has_ui = true
        registry._has_ui = function() return _G.has_ui end
      ]])
    end,
    post_once = child.stop,
  },
})

-- paths -----------------------------------------------------------------

T["dir() is under stdpath('state')"] = function()
  eq(
    child.lua_get("registry.dir()"),
    child.lua_get([[vim.fn.stdpath("state") .. "/explore-with-ai/servers"]])
  )
end

T["path() is <pid>.json in dir()"] = function()
  eq(
    child.lua_get("registry.path()"),
    child.lua_get("registry.dir()") .. "/" .. child_pid() .. ".json"
  )
end

-- _entry ----------------------------------------------------------------

T["_entry()"] = MiniTest.new_set()

T["_entry()"]["describes this process"] = function()
  local before = os.time()
  local e = child.lua_get([[registry._entry("/tmp/me.sock")]])
  eq(e.socket, "/tmp/me.sock")
  eq(e.pid, child_pid())
  eq(e.cwd, child.lua_get("vim.fn.getcwd(-1, -1)"))
  eq(e.updated_at >= before and e.updated_at <= os.time(), true)
end

T["_entry()"]["uses the global cwd, not the window's or the tab's"] = function()
  child.lua([[
    _G.global = vim.fn.getcwd(-1, -1)
    vim.cmd.tcd(vim.env.VIMRUNTIME)
    vim.cmd.lcd(vim.env.VIMRUNTIME .. "/lua")
  ]])
  eq(child.lua_get([[registry._entry("s").cwd]]), child.lua_get("_G.global"))
end

-- _has_ui ---------------------------------------------------------------

T["_has_ui()"] = MiniTest.new_set()

T["_has_ui()"]["is false when no UI is attached"] = function()
  eq(child.lua_get("vim.api.nvim_list_uis()"), {})
  eq(child.lua_get("real_has_ui()"), false)
end

T["_has_ui()"]["is true when a UI is attached"] = function()
  child.lua("vim.api.nvim_list_uis = function() return { { width = 80 } } end")
  eq(child.lua_get("real_has_ui()"), true)
end

-- _write ----------------------------------------------------------------

T["_write()"] = MiniTest.new_set()

T["_write()"]["creates the directory and writes the entry"] = function()
  child.lua("registry._write(registry.path(), ...)", { entry() })
  eq(own_file(), entry())
end

T["_write()"]["replaces the previous contents"] = function()
  child.lua("registry._write(registry.path(), ...)", { entry() })
  local newer = vim.tbl_extend("force", entry(), { updated_at = 2 })
  child.lua("registry._write(registry.path(), ...)", { newer })
  eq(own_file(), newer)
end

T["_write()"]["leaves no temporary file behind"] = function()
  child.lua("registry._write(registry.path(), ...)", { entry() })
  eq(files_in_dir(), { child_pid() .. ".json" })
end

T["_write()"]["raises when the directory cannot be created"] = function()
  -- A regular file where the directory should be makes mkdir fail.
  child.lua([[
    vim.fn.mkdir(vim.fs.dirname(registry.dir()), "p")
    vim.fn.writefile({}, registry.dir())
  ]])
  child.lua([[ok, err = pcall(registry._write, registry.path(), ...)]], { entry() })
  eq(child.lua_get("ok"), false)
  -- The error (E739 from mkdir) names the directory, not the temporary file.
  eq(
    child.lua_get([[err:find("E739: Cannot create directory " .. registry.dir(), 1, true) ~= nil]]),
    true
  )
end

T["_write()"]["raises and leaves no file when encoding fails"] = function()
  -- A function cannot be encoded as JSON.
  eq(child.lua_get("pcall(registry._write, registry.path(), { f = print })"), false)
  eq(child.lua_get("vim.fn.isdirectory(registry.dir())"), 0)
end

-- Makes the file that io.open returns fail on `method` (write or close), as
-- on a full disk. The temporary file is still created for real.
local function fail_on(method)
  child.lua(
    [[
    local method = ...
    _G.real_open = io.open
    io.open = function(path, mode)
      local f = assert(_G.real_open(path, mode))
      local proxy = {}
      function proxy:write(...) return f:write(...) end
      function proxy:close() return f:close() end
      proxy[method] = function()
        if method == "close" then f:close() end
        return nil, "No space left on device"
      end
      return proxy
    end
  ]],
    { method }
  )
end

-- The old file must survive a failed write, and no temporary file may be left
-- behind. io.open is replaced only after the old file is written.
local function check_failed_write_keeps_old_file(method)
  child.lua("registry._write(registry.path(), ...)", { entry() })
  fail_on(method)
  local newer = vim.tbl_extend("force", entry(), { updated_at = 2 })
  eq(child.lua_get("pcall(registry._write, registry.path(), ...)", { newer }), false)
  child.lua("io.open = _G.real_open")
  eq(own_file(), entry())
  eq(files_in_dir(), { child_pid() .. ".json" })
end

T["_write()"]["keeps the old file when writing fails"] = function()
  check_failed_write_keeps_old_file("write")
end

T["_write()"]["keeps the old file when closing fails"] = function()
  check_failed_write_keeps_old_file("close")
end

T["_write()"]["removes the temporary file when the rename fails"] = function()
  -- A non-empty directory where the file should be makes rename fail.
  child.lua([[vim.fn.mkdir(registry.path() .. "/x", "p")]])
  eq(child.lua_get("pcall(registry._write, registry.path(), ...)", { entry() }), false)
  eq(files_in_dir(), { child_pid() .. ".json" })
end

-- _guarded --------------------------------------------------------------

T["_guarded()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua([[
        _G.warnings = {}
        vim.notify = function(msg, level) table.insert(_G.warnings, { msg, level }) end
      ]])
    end,
  },
})

T["_guarded()"]["runs fn and stays quiet when it succeeds"] = function()
  child.lua("registry._guarded(function() _G.ran = true end)")
  eq(child.lua_get("_G.ran"), true)
  eq(child.lua_get("_G.warnings"), {})
end

T["_guarded()"]["turns an error into a warning instead of raising"] = function()
  eq(child.lua_get([[pcall(registry._guarded, function() error("boom", 0) end)]]), true)
  eq(
    child.lua_get("_G.warnings"),
    { { "explore-with-ai: registry: boom", child.lua_get("vim.log.levels.WARN") } }
  )
end

T["_guarded()"]["warns only once for the same error"] = function()
  child.lua([[registry._guarded(function() error("boom", 0) end)]])
  child.lua([[registry._guarded(function() error("boom", 0) end)]])
  eq(#child.lua_get("_G.warnings"), 1)
end

T["_guarded()"]["warns again for a different error"] = function()
  child.lua([[registry._guarded(function() error("boom", 0) end)]])
  child.lua([[registry._guarded(function() error("bang", 0) end)]])
  eq(#child.lua_get("_G.warnings"), 2)
end

-- register / unregister ---------------------------------------------------

T["register()"] = MiniTest.new_set()

T["register()"]["writes this process's file with its socket"] = function()
  child.lua("registry.register()")
  local e = own_file()
  eq(e.pid, child_pid())
  eq(e.socket, child.lua_get("vim.v.servername"))
end

T["register()"]["leaves other processes' files alone"] = function()
  child.lua([[
    vim.fn.mkdir(registry.dir(), "p")
    vim.fn.writefile({ "not even json" }, registry.dir() .. "/1.json")
  ]])
  child.lua("registry.register()")
  eq(child.lua_get([[vim.fn.readfile(registry.dir() .. "/1.json")]]), { "not even json" })
end

T["register()"]["writes nothing without a socket"] = function()
  child.lua("vim.fn.serverstop(vim.v.servername)")
  eq(child.lua_get("vim.v.servername"), "")
  child.lua("registry.register()")
  eq(own_file(), vim.NIL)
end

T["register()"]["removes the file once the socket is stopped"] = function()
  child.lua("registry.register()")
  child.lua("vim.fn.serverstop(vim.v.servername)")
  child.lua("registry.register()")
  eq(own_file(), vim.NIL)
end

T["register()"]["writes nothing without a UI"] = function()
  child.lua("_G.has_ui = false")
  child.lua("registry.register()")
  eq(own_file(), vim.NIL)
end

T["register()"]["removes the file once the last UI is gone"] = function()
  child.lua("registry.register()")
  child.lua("_G.has_ui = false")
  child.lua("registry.register()")
  eq(own_file(), vim.NIL)
end

T["unregister()"] = MiniTest.new_set()

T["unregister()"]["removes this process's file only"] = function()
  child.lua([[
    vim.fn.mkdir(registry.dir(), "p")
    vim.fn.writefile({ "{}" }, registry.dir() .. "/1.json")
  ]])
  child.lua("registry.register()")
  child.lua("registry.unregister()")
  eq(files_in_dir(), { "1.json" })
end

T["unregister()"]["does nothing when the file is already gone"] = function()
  eq(child.lua_get("pcall(registry.unregister)"), true)
end

T["unregister()"]["raises when the file cannot be removed"] = function()
  -- A non-empty directory where the file should be makes remove fail.
  child.lua([[vim.fn.mkdir(registry.path() .. "/x", "p")]])
  child.lua("ok, err = pcall(registry.unregister)")
  eq(child.lua_get("ok"), false)
  eq(child.lua_get([[err:find("removing " .. registry.path(), 1, true) ~= nil]]), true)
end

-- start -----------------------------------------------------------------

T["start()"] = MiniTest.new_set()

T["start()"]["writes right away when called after startup"] = function()
  eq(child.lua_get("vim.v.vim_did_enter"), 1)
  child.lua("registry.start()")
  eq(own_file().pid, child_pid())
end

T["start()"]["registers on VimEnter"] = function()
  -- The child has already started, so VimEnter is fired by hand: this checks
  -- the autocmd that writes the file when setup() runs during startup.
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua([[vim.api.nvim_exec_autocmds("VimEnter", {})]])
  eq(own_file().pid, child_pid())
end

T["start()"]["registers again on :cd"] = function()
  child.lua("registry.start()")
  child.lua("vim.cmd.cd(vim.env.VIMRUNTIME)")
  -- Compare with what nvim reports: on macOS /tmp resolves to /private/tmp.
  eq(own_file().cwd, child.lua_get("vim.fn.getcwd(-1, -1)"))
end

T["start()"]["registers again when 'autochdir' changes the cwd"] = function()
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua([[
    vim.o.autochdir = true
    vim.cmd.edit(vim.env.VIMRUNTIME .. "/lua/vim/_editor.lua")
  ]])
  eq(own_file().cwd, child.lua_get("vim.fn.getcwd(-1, -1)"))
end

T["start()"]["does not register again on :lcd or :tcd"] = function()
  -- The entry holds the global cwd, which :lcd / :tcd do not change.
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua("vim.cmd.lcd(vim.env.VIMRUNTIME)")
  child.lua("vim.cmd.tcd(vim.env.VIMRUNTIME)")
  eq(own_file(), vim.NIL)
end

T["start()"]["registers again on FocusGained"] = function()
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua([[vim.api.nvim_exec_autocmds("FocusGained", {})]])
  eq(own_file().pid, child_pid())
end

T["start()"]["unregisters on VimLeavePre"] = function()
  child.lua("registry.start()")
  child.lua([[vim.api.nvim_exec_autocmds("VimLeavePre", {})]])
  eq(own_file(), vim.NIL)
end

T["start()"]["does not register autocmds twice"] = function()
  child.lua("registry.start()")
  child.lua("registry.start()")
  local n = child.lua_get([[#vim.api.nvim_get_autocmds({ group = "explore_with_ai_registry" })]])
  -- VimEnter, UIEnter, FocusGained, DirChanged (global), DirChanged (auto),
  -- UILeave, VimLeavePre
  eq(n, 7)
end

T["start()"]["runs register through _guarded"] = function()
  child.lua([[
    vim.fn.mkdir(vim.fs.dirname(registry.dir()), "p")
    vim.fn.writefile({}, registry.dir())
    _G.warnings = {}
    vim.notify = function(msg, level) table.insert(_G.warnings, { msg, level }) end
  ]])
  child.lua("registry.start()")
  local warnings = child.lua_get("_G.warnings")
  eq(#warnings, 1)
  eq(warnings[1][2], child.lua_get("vim.log.levels.WARN"))
end

-- with a real UI ----------------------------------------------------------

-- These use real UIs instead of the _G.has_ui switch, so UIEnter, UILeave and
-- nvim_list_uis() come from Neovim itself.
T["with a real UI"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua("registry._has_ui = real_has_ui")
    end,
  },
})

T["with a real UI"]["registers when a UI attaches"] = function()
  -- e.g. nvim --listen started first, and a UI attached later
  child.lua("registry.start()")
  eq(own_file(), vim.NIL)
  attach_ui()
  eq(own_file().pid, child_pid())
end

T["with a real UI"]["removes the file when the last UI leaves"] = function()
  child.lua("registry.start()")
  detach_ui(attach_ui())
  eq(own_file(), vim.NIL)
end

T["with a real UI"]["leaves the file as it is when another UI remains"] = function()
  child.lua("registry.start()")
  local first = attach_ui()
  attach_ui()
  -- An old updated_at shows whether the file is written again.
  child.lua("registry._write(registry.path(), ...)", { entry() })
  detach_ui(first)
  eq(own_file(), entry())
end

return T

---@diagnostic disable: invisible
-- Tests for lua/read_with_ai/core/registry.lua. tests/minimal_init.lua points
-- stdpath("state") at a fresh temporary directory for each child.
--
-- Each internal step (registry._*) has its own unit tests, so a failure points
-- at one small function. register() / unregister() / start() tests check only what
-- they add on top of those steps.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

-- The test runner's own pid: alive, and not the child's.
local live_pid = vim.fn.getpid()

-- A pid that is certainly gone: start a process and wait for it to exit.
local function dead_pid()
  local proc = vim.system({ "true" })
  proc:wait()
  return proc.pid
end

local function entry(pid)
  return { socket = "/tmp/other.sock", pid = pid, cwd = "/other", updated_at = 1 }
end

local function child_pid()
  return child.lua_get("vim.fn.getpid()")
end

-- The servers list in the child's servers.json, or nil if there is no file.
local function servers()
  return child.lua([[
    local f = io.open(registry.path(), "r")
    if f == nil then return vim.NIL end
    local text = f:read("*a")
    f:close()
    return vim.json.decode(text).servers
  ]])
end

local function write_file(text)
  child.lua(
    [[
    vim.fn.mkdir(vim.fs.dirname(registry.path()), "p")
    local f = io.open(registry.path(), "w")
    f:write(...)
    f:close()
  ]],
    { text }
  )
end

local function write_servers(list)
  write_file(vim.json.encode({ servers = list }))
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[registry = require("read_with_ai.core.registry")]])
    end,
    post_once = child.stop,
  },
})

T["path() is under stdpath('state')"] = function()
  eq(
    child.lua_get("registry.path()"),
    child.lua_get([[vim.fn.stdpath("state") .. "/read-with-ai/servers.json"]])
  )
end

-- _alive ----------------------------------------------------------------

T["_alive()"] = MiniTest.new_set()

T["_alive()"]["is true for a running process"] = function()
  eq(child.lua_get("registry._alive(...)", { live_pid }), true)
end

T["_alive()"]["is true for a process owned by another user"] = function()
  -- pid 1 (launchd / init) always exists; kill(1, 0) fails with EPERM
  -- unless the tests run as root, and either way it is alive.
  eq(child.lua_get("registry._alive(1)"), true)
end

T["_alive()"]["is false for a process that has exited"] = function()
  eq(child.lua_get("registry._alive(...)", { dead_pid() }), false)
end

T["_alive()"]["is false for a pid that is not a positive integer"] = function()
  -- kill(0, 0) and kill(-1, 0) address process groups and succeed.
  eq(child.lua_get("registry._alive(0)"), false)
  eq(child.lua_get("registry._alive(-1)"), false)
  eq(child.lua_get("registry._alive(1.5)"), false)
end

-- _decode ---------------------------------------------------------------

T["_decode()"] = MiniTest.new_set()

T["_decode()"]["returns the servers list"] = function()
  local text = vim.json.encode({ servers = { entry(1), entry(2) } })
  eq(child.lua_get("registry._decode(...)", { text }), { entry(1), entry(2) })
end

T["_decode()"]["is empty for text that is not JSON"] = function()
  eq(child.lua_get([[registry._decode("{ not json")]]), {})
end

T["_decode()"]["is empty for JSON of the wrong shape"] = function()
  eq(child.lua_get([[registry._decode("123")]]), {})
  eq(child.lua_get([[registry._decode('{"servers":"x"}')]]), {})
  eq(child.lua_get([[registry._decode("{}")]]), {})
end

T["_decode()"]["drops entries that are not tables with a numeric pid"] = function()
  local text = vim.json.encode({ servers = { "oops", { pid = "1" }, entry(1) } })
  eq(child.lua_get("registry._decode(...)", { text }), { entry(1) })
end

-- _others ---------------------------------------------------------------

T["_others()"] = MiniTest.new_set()

T["_others()"]["drops the entry of self_pid"] = function()
  eq(child.lua_get("registry._others(...)", { { entry(live_pid) }, live_pid }), {})
end

T["_others()"]["keeps entries of live processes"] = function()
  eq(child.lua_get("registry._others(...)", { { entry(1) }, live_pid }), { entry(1) })
end

T["_others()"]["drops entries of dead processes"] = function()
  eq(child.lua_get("registry._others(...)", { { entry(dead_pid()) }, live_pid }), {})
end

-- _read_others ----------------------------------------------------------

T["_read_others()"] = MiniTest.new_set()

T["_read_others()"]["is empty when the file does not exist"] = function()
  eq(child.lua_get("registry._read_others(registry.path())"), {})
end

T["_read_others()"]["returns the live entries of other processes"] = function()
  write_servers({ entry(1), entry(child_pid()), entry(dead_pid()) })
  eq(child.lua_get("registry._read_others(registry.path())"), { entry(1) })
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

-- _write ----------------------------------------------------------------

T["_write()"] = MiniTest.new_set()

T["_write()"]["creates the directory and writes the servers list"] = function()
  child.lua("registry._write(registry.path(), ...)", { { entry(1) } })
  eq(servers(), { entry(1) })
end

T["_write()"]["writes an empty list as []"] = function()
  child.lua("registry._write(registry.path(), {})")
  eq(child.lua_get("vim.fn.readfile(registry.path())"), { [[{"servers":[]}]] })
end

T["_write()"]["leaves no temporary file behind"] = function()
  child.lua("registry._write(registry.path(), {})")
  eq(child.lua_get("vim.fn.readdir(vim.fs.dirname(registry.path()))"), { "servers.json" })
end

T["_write()"]["raises when the file cannot be written"] = function()
  -- A regular file where the directory should be makes mkdir fail.
  child.lua([[
    local dir = vim.fs.dirname(registry.path())
    vim.fn.mkdir(vim.fs.dirname(dir), "p")
    vim.fn.writefile({}, dir)
  ]])
  eq(child.lua_get("pcall(registry._write, registry.path(), {})"), false)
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

-- The old servers.json must survive a failed write, and no temporary file
-- may be left behind. io.open is replaced only after the old file is written.
local function check_failed_write_keeps_old_file(method)
  write_servers({ entry(1) })
  fail_on(method)
  eq(child.lua_get("pcall(registry._write, registry.path(), {})"), false)
  child.lua("io.open = _G.real_open")
  eq(servers(), { entry(1) })
  eq(child.lua_get("vim.fn.readdir(vim.fs.dirname(registry.path()))"), { "servers.json" })
end

T["_write()"]["keeps the old file when writing fails"] = function()
  check_failed_write_keeps_old_file("write")
end

T["_write()"]["keeps the old file when closing fails"] = function()
  check_failed_write_keeps_old_file("close")
end

T["_write()"]["removes the temporary file when the rename fails"] = function()
  -- A non-empty directory where servers.json should be makes rename fail.
  child.lua([[vim.fn.mkdir(registry.path() .. "/x", "p")]])
  eq(child.lua_get("pcall(registry._write, registry.path(), {})"), false)
  eq(child.lua_get("vim.fn.readdir(vim.fs.dirname(registry.path()))"), { "servers.json" })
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
    { { "read-with-ai: servers.json: boom", child.lua_get("vim.log.levels.WARN") } }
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

T["register()"]["adds this process's entry to the others"] = function()
  write_servers({ entry(1) })
  child.lua("registry.register()")
  local list = servers()
  eq(#list, 2)
  eq(list[1], entry(1))
  eq(list[2].pid, child_pid())
  eq(list[2].socket, child.lua_get("vim.v.servername"))
end

T["register()"]["replaces its own entry instead of adding another"] = function()
  child.lua("registry.register()")
  child.lua("registry.register()")
  eq(#servers(), 1)
end

T["register()"]["does nothing without a socket"] = function()
  child.lua("vim.fn.serverstop(vim.v.servername)")
  eq(child.lua_get("vim.v.servername"), "")
  child.lua("registry.register()")
  eq(servers(), vim.NIL)
end

T["unregister()"] = MiniTest.new_set()

T["unregister()"]["keeps only the others"] = function()
  write_servers({ entry(1) })
  child.lua("registry.register()")
  child.lua("registry.unregister()")
  eq(servers(), { entry(1) })
end

T["unregister()"]["can be called again after the entry is gone"] = function()
  write_servers({ entry(1) })
  child.lua("registry.register()")
  child.lua("registry.unregister()")
  child.lua("registry.unregister()")
  eq(servers(), { entry(1) })
end

T["unregister()"]["does nothing when the file does not exist"] = function()
  child.lua("registry.unregister()")
  eq(servers(), vim.NIL)
end

-- start -----------------------------------------------------------------

T["start()"] = MiniTest.new_set()

T["start()"]["writes right away when called after startup"] = function()
  eq(child.lua_get("vim.v.vim_did_enter"), 1)
  child.lua("registry.start()")
  eq(#servers(), 1)
end

T["start()"]["registers on VimEnter"] = function()
  -- The child has already started, so VimEnter is fired by hand: this checks
  -- the autocmd that writes the entry when setup() runs during startup.
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua([[vim.api.nvim_exec_autocmds("VimEnter", {})]])
  eq(#servers(), 1)
end

T["start()"]["registers again on DirChanged"] = function()
  child.lua("registry.start()")
  child.lua([[vim.cmd.cd(vim.fn.stdpath("state"))]])
  -- Compare with what nvim reports: on macOS /tmp resolves to /private/tmp.
  eq(servers()[1].cwd, child.lua_get("vim.fn.getcwd(-1, -1)"))
end

T["start()"]["does not register again on :lcd or :tcd"] = function()
  -- The entry holds the global cwd, which :lcd / :tcd do not change.
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua("vim.cmd.lcd(vim.env.VIMRUNTIME)")
  child.lua("vim.cmd.tcd(vim.env.VIMRUNTIME)")
  eq(servers(), vim.NIL)
end

T["start()"]["registers again on FocusGained"] = function()
  child.lua("registry.start()")
  child.lua("vim.fn.delete(registry.path())")
  child.lua([[vim.api.nvim_exec_autocmds("FocusGained", {})]])
  eq(#servers(), 1)
end

T["start()"]["unregisters on VimLeavePre"] = function()
  child.lua("registry.start()")
  child.lua([[vim.api.nvim_exec_autocmds("VimLeavePre", {})]])
  eq(servers(), {})
end

T["start()"]["does not register autocmds twice"] = function()
  child.lua("registry.start()")
  child.lua("registry.start()")
  local n = child.lua_get([[#vim.api.nvim_get_autocmds({ group = "read_with_ai_registry" })]])
  eq(n, 4)
end

T["start()"]["runs register through _guarded"] = function()
  child.lua([[
    local dir = vim.fs.dirname(registry.path())
    vim.fn.mkdir(vim.fs.dirname(dir), "p")
    vim.fn.writefile({}, dir)
    _G.warnings = {}
    vim.notify = function(msg, level) table.insert(_G.warnings, { msg, level }) end
  ]])
  child.lua("registry.start()")
  local warnings = child.lua_get("_G.warnings")
  eq(#warnings, 1)
  eq(warnings[1][2], child.lua_get("vim.log.levels.WARN"))
end

return T

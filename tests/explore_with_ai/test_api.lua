local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        api = require("explore_with_ai.api")
        state = require("explore_with_ai.state")
        rpc = require("explore_with_ai.rpc")
        a = vim.api
        original = a.nvim_get_current_win()
        dir = vim.fn.tempname()
        vim.fn.mkdir(dir)
        dir = vim.fn.resolve(dir)
        path = dir .. "/sample file.lua"
        vim.fn.writefile({"function sample()", "  return 1", "end"}, path)
        function snapshot()
          local ns = require("explore_with_ai.core.focus").ns
          return {
            buf = a.nvim_get_current_buf(),
            win = a.nvim_get_current_win(),
            view = vim.fn.winsaveview(),
            marks = a.nvim_buf_get_extmarks(0, ns, 0, -1, {details = true}),
            state = vim.deepcopy(state),
            jumps = vim.fn.getjumplist(),
          }
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["get_location reports an empty unnamed buffer"] = function()
  eq(
    child.lua_get("api.get_location({})"),
    { file = "", line = 1, col = 1, annotations = 0, depth = 0 }
  )
end

T["get_location reports a one-based byte column and word"] = function()
  child.lua([[
    a.nvim_set_current_line("字 token")
    a.nvim_win_set_cursor(0, {1, 4})
  ]])
  local result = child.lua_get("api.get_location({})")
  eq(result.col, 5)
  eq(result.word, "token")
end

T["the first call skips a floating window without leaving it"] = function()
  child.lua([[
    float = a.nvim_open_win(a.nvim_create_buf(false, true), true,
      {relative="editor", width=10, height=2, row=1, col=1})
    api.get_location({})
  ]])
  eq(child.lua_get("state.win == original and a.nvim_get_current_win() == float"), true)
end

T["a special buffer in the current window is still the target"] = function()
  child.lua([[vim.cmd("new"); vim.bo.buftype = "nofile"; api.get_location({})]])
  eq(child.lua_get("state.win == a.nvim_get_current_win()"), true)
end

T["open keeps targeting the pinned window"] = function()
  child.lua([[
    api.get_location({})
    vim.cmd("new")
    other = a.nvim_get_current_win()
    api.open({file=path, line=2})
  ]])
  eq(child.lua_get("a.nvim_get_current_win() == other and a.nvim_buf_get_name(0) == ''"), true)
  eq(child.lua_get("api.get_location({}).word"), "return")
  eq(child.lua_get("api.read_range({start=2,['end']=2}).lines"), { "  return 1" })
end

T["a closed target is replaced"] = function()
  child.lua([[
    api.get_location({})
    vim.cmd("new")
    a.nvim_win_close(original, true)
    api.get_location({})
  ]])
  eq(child.lua_get("state.win == a.nvim_get_current_win()"), true)
end

T["a failed first call does not select a window"] = function()
  child.lua([[rpc.dispatch("focus", {ranges={{start=1, symbol="missing"}}})]])
  eq(child.lua_get("state.win == nil"), true)
end

T["read_range reads an unloaded file without creating a buffer"] = function()
  child.lua([[before = a.nvim_list_bufs()]])
  local result = child.lua_get([[api.read_range({file=path,start=2,["end"]=100})]])
  eq(result, {
    file = child.lua_get("path"),
    start = 2,
    ["end"] = 3,
    total = 3,
    lines = { "  return 1", "end" },
  })
  eq(child.lua_get("vim.deep_equal(before, a.nvim_list_bufs())"), true)
end

T["read_range prefers hidden unsaved text"] = function()
  child.lua([[
    api.open({file=path})
    a.nvim_set_current_line("unsaved")
    vim.cmd("hide enew")
  ]])
  eq(child.lua_get([[api.read_range({file=path,start=1,["end"]=1}).lines]]), { "unsaved" })
end

T["read_range treats a nil file as the target buffer"] = function()
  child.lua([[a.nvim_set_current_line("here")]])
  eq(child.lua_get([[api.read_range({file=vim.NIL,start=1.0,["end"]=1.0}).lines]]), { "here" })
end

for _, count in ipairs({ 500, 501 }) do
  T["read_range limits a request for " .. count .. " lines"] = function()
    child.lua([[vim.fn.writefile(vim.tbl_map(tostring, vim.fn.range(1, 502)), path)]])
    local result =
      child.lua_get(('api.read_range({file=path,start=2,["end"]=%d})'):format(count + 1))
    eq(#result.lines, 500)
    eq(result.lines[500], "501")
    eq(result["end"], 501)
    eq(result.next, count == 501 and 502 or nil)
    eq(result.total, 502)
  end
end

T["relative paths round-trip against the global cwd despite lcd"] = function()
  child.lua([[
    vim.cmd("cd " .. vim.fn.fnameescape(dir))
    vim.fn.mkdir(dir .. "/nested")
    vim.cmd("lcd nested")
    result = api.open({file="sample file.lua"})
  ]])
  eq(child.lua_get("result.file"), "sample file.lua")
  eq(child.lua_get([[api.read_range({file=result.file,start=3,["end"]=3}).lines]]), { "end" })
  eq(child.lua_get("api.get_location({}).file"), "sample file.lua")
end

T["a sibling of the cwd keeps its absolute path"] = function()
  child.lua(
    [[vim.fn.mkdir(dir .. "/sample"); vim.cmd("cd " .. vim.fn.fnameescape(dir .. "/sample"))]]
  )
  eq(child.lua_get("api.open({file=path}).file"), child.lua_get("path"))
end

T["open expands a home-relative path"] = function()
  child.lua([[vim.env.HOME = dir]])
  eq(child.lua_get([[api.open({file="~/sample file.lua"}).file]]), child.lua_get("path"))
end

for _, method in ipairs({ "open", "read_range" }) do
  for _, file in ipairs({ "dir", "path .. '.missing'" }) do
    T[method .. " rejects " .. file] = function()
      eq(
        child.lua_get(
          ('rpc.dispatch("%s",{file=%s,start=1,["end"]=1}).error.code'):format(method, file)
        ),
        "FILE_NOT_FOUND"
      )
    end
  end
end

T["open places the cursor at the first nonblank and focuses the line"] = function()
  child.lua([[vim.cmd("filetype on")]])
  eq(
    child.lua_get("api.open({file=path,line=2.0})"),
    { file = child.lua_get("path"), line = 2, col = 3, symbol = "sample" }
  )
  eq(
    child.lua_get("api.get_location({}).focus"),
    { file = child.lua_get("path"), ranges = { { start = 2, ["end"] = 2 } } }
  )
end

T["open without a line clears the focus and keeps the cursor"] = function()
  child.lua([[api.open({file=path,line=2}); api.open({file=path,line=vim.NIL})]])
  eq(child.lua_get("a.nvim_win_get_cursor(0)"), { 2, 2 })
  eq(child.lua_get("state.current == nil and #snapshot().marks == 0"), true)
end

for _, hidden in ipairs({ true, false }) do
  T["open preserves unsaved changes with hidden=" .. tostring(hidden)] = function()
    child.lua("vim.o.hidden = " .. tostring(hidden))
    child.lua([[
      old = a.nvim_get_current_buf()
      a.nvim_set_current_line("unsaved")
      seq = vim.fn.undotree().seq_last
      api.open({file=path})
    ]])
    eq(child.lua_get("a.nvim_buf_get_lines(old,0,-1,true)"), { "unsaved" })
    eq(child.lua_get("vim.bo[old].modified"), true)
    eq(
      child.lua_get("a.nvim_buf_call(old, function() return vim.fn.undotree().seq_last end) == seq"),
      true
    )
    eq(child.lua_get("vim.o.hidden"), hidden)
  end
end

T["open does not reload the file already shown"] = function()
  child.lua([[
    api.open({file=path})
    a.nvim_buf_set_lines(0,-1,-1,false,{"unsaved"})
    api.open({file=path,line=4})
  ]])
  eq(child.lua_get("a.nvim_get_current_line()"), "unsaved")
  eq(child.lua_get("vim.bo.modified"), true)
end

T["open records the previous location in the jumplist"] = function()
  child.lua([[
    old = a.nvim_get_current_buf()
    a.nvim_buf_set_lines(0,0,-1,false,{"one","two"})
    a.nvim_win_set_cursor(0,{2,1})
    vim.cmd("clearjumps")
    api.open({file=path,line=1})
  ]])
  eq(
    child.lua_get("vim.fn.getjumplist()[1]"),
    { { bufnr = child.lua_get("old"), lnum = 2, col = 1, coladd = 0 } }
  )
end

T["a file with a leftover swap opens read-only without asking"] = function()
  -- Another process, as Neovim ignores a swap file of its own.
  child.lua([[
    swaps = dir .. "/swap"
    vim.fn.mkdir(swaps)
    local script = dir .. "/leave_swap.lua"
    vim.fn.writefile({
      "vim.o.directory, vim.o.updatecount, vim.o.swapfile = arg[1], 200, true",
      "vim.cmd.edit(vim.fn.fnameescape(arg[2]))",
      "vim.api.nvim_set_current_line('recoverable')",
      "vim.cmd('silent preserve')",
      "local swap = vim.fn.swapname('')",
      "local data = vim.fn.readfile(swap, 'b')",
      "vim.cmd('bwipeout!')",
      "vim.fn.writefile(data, swap, 'b')",
    }, script)
    vim.system({vim.v.progpath, "--headless", "--clean", "-l", script, swaps, path}):wait()
    left = #vim.fn.readdir(swaps)
    vim.o.directory = swaps
    vim.o.updatecount = 200
    vim.o.swapfile = true
    function handlers() return #a.nvim_get_autocmds({event="SwapExists"}) end
    before = handlers()
    result = rpc.dispatch("open", {file=path})
  ]])
  eq(child.lua_get("left"), 1)
  eq(child.lua_get("result.ok"), true)
  eq(child.lua_get("vim.bo.readonly"), true)
  eq(child.lua_get("a.nvim_get_current_line()"), "function sample()")
  eq(child.lua_get("handlers() == before"), true)
end

T["open lets the user's autocmds set up the window"] = function()
  child.lua([[
    a.nvim_create_autocmd("BufReadPost", {
      callback = function() vim.cmd("setlocal nowrap | normal! 3G") end,
    })
    api.get_location({})
    vim.cmd("new")
    api.open({file=path})
  ]])
  eq(child.lua_get("vim.wo[original].wrap"), false)
  eq(child.lua_get("a.nvim_win_get_cursor(original)[1]"), 3)
end

T["open finds a new file that is not saved yet"] = function()
  child.lua([[
    name = dir .. "/new.lua"
    vim.cmd("edit " .. name)
    a.nvim_set_current_line("draft")
    vim.cmd("hide enew")
  ]])
  eq(child.lua_get("api.open({file=name,line=1}).file"), child.lua_get("name"))
  eq(child.lua_get("a.nvim_get_current_line()"), "draft")
end

T["open lets an unmodified buffer follow its bufhidden"] = function()
  child.lua([[
    old = a.nvim_get_current_buf()
    vim.bo.bufhidden = "wipe"
    api.open({file=path})
  ]])
  eq(child.lua_get("a.nvim_buf_is_valid(old)"), false)
end

T["focus returns word positions but get_location only exposes ranges"] = function()
  child.lua([[
    a.nvim_set_current_line("x x")
    result = api.focus({ranges={{start=1.0,["end"]=vim.NIL,symbol="x",occurrence=2.0}}})
  ]])
  eq(
    child.lua_get("result"),
    { file = "", ranges = { { start = 1, ["end"] = 1, words = { { 1, 2, 3 } } } } }
  )
  eq(child.lua_get("state.current.ranges"), child.lua_get("result.ranges"))
  eq(
    child.lua_get("api.get_location({}).focus"),
    { file = "", ranges = { { start = 1, ["end"] = 1 } } }
  )
end

T["focus treats nil symbol and occurrence as omitted"] = function()
  eq(
    child.lua_get(
      [[#api.focus({ranges={{start=1,symbol=vim.NIL,occurrence=vim.NIL}}}).ranges[1].words]]
    ),
    0
  )
end

T["a missing occurrence reports its range and match count"] = function()
  child.lua([[a.nvim_set_current_line("x x")]])
  local err = child.lua_get(
    [[rpc.dispatch("focus",{ranges={{start=1},{start=1,symbol="x",occurrence=3}}}).error]]
  )
  eq(err.code, "SYMBOL_NOT_FOUND")
  eq(err.data, { index = 2, symbol = "x", found = 2 })
end

for _, case in ipairs({
  { "open", "{file=path,line=4}", "INVALID_ARGS" },
  { "open", "{file=path..'.missing'}", "FILE_NOT_FOUND" },
  { "focus", "{{start=1},{start=4}}", "INVALID_ARGS" },
  { "focus", "{{start=1},{start=2,symbol='missing'}}", "SYMBOL_NOT_FOUND" },
}) do
  T[case[1] .. " preserves view, marks and state on " .. case[3]] = function()
    child.lua([[
      a.nvim_buf_set_lines(0,0,-1,false,{"one","two"})
      a.nvim_win_set_cursor(0,{2,1})
      api.focus({ranges={{start=1,symbol="one"}}})
      before = snapshot()
    ]])
    local params = case[1] == "focus" and "{ranges=" .. case[2] .. "}" or case[2]
    eq(child.lua_get(('rpc.dispatch("%s",%s).error.code'):format(case[1], params)), case[3])
    eq(child.lua_get("snapshot()"), child.lua_get("before"))
  end
end

for _, command in ipairs({ "bunload", "bwipeout" }) do
  T["get_location omits focus after " .. command] = function()
    child.lua([[
      api.open({file=path,line=2})
      buf = a.nvim_get_current_buf()
      vim.cmd("enew")
    ]])
    child.lua(('vim.cmd("%s " .. buf)'):format(command))
    eq(child.lua_get("api.get_location({}).focus == nil"), true)
  end
end

T["clear_focus clears marks without moving the cursor or scrolling"] = function()
  child.lua([[api.open({file=path,line=2}); before = snapshot(); api.clear_focus({})]])
  eq(child.lua_get("snapshot().view"), child.lua_get("before.view"))
  eq(child.lua_get("state.current == nil and #snapshot().marks == 0"), true)
end

T["the public API leaves text, modified and undo history intact"] = function()
  child.lua([[
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    seq = vim.fn.undotree().seq_last
    api.open({file=path,line=2})
    api.get_location({})
    api.read_range({start=1,["end"]=3})
    api.focus({ranges={{start=1,symbol="sample"}}})
    api.clear_focus({})
  ]])
  eq(
    child.lua_get("a.nvim_buf_get_lines(0,0,-1,true)"),
    { "function sample()", "  return 1", "end" }
  )
  eq(child.lua_get("vim.bo.modified"), false)
  eq(child.lua_get("vim.fn.undotree().seq_last == seq"), true)
end

T["open preserves edits and restores a destructive bufhidden policy"] = function()
  child.lua([[
    old = a.nvim_get_current_buf()
    vim.bo.bufhidden = "wipe"
    a.nvim_set_current_line("unsaved")
    api.open({file=path})
  ]])
  eq(child.lua_get("a.nvim_buf_get_lines(old,0,-1,true)"), { "unsaved" })
  eq(child.lua_get("vim.bo[old].bufhidden"), "wipe")
end

T["open records a jump within the same buffer"] = function()
  child.lua([[
    api.open({file=path,line=2})
    vim.cmd("clearjumps")
    api.open({file=path,line=3})
  ]])
  eq(child.lua_get("vim.fn.getjumplist()[1][1].lnum"), 2)
end

T["open lists the buffer"] = function()
  child.lua("api.open({file=path})")
  eq(child.lua_get("vim.bo.buflisted"), true)
end

-- The new content has another size, so the change is noticed within one second.
local change_on_disk = [[
  api.open({file=path})
  a.nvim_win_set_cursor(0, {3, 0})
  function handlers() return #a.nvim_get_autocmds({event="FileChangedShell"}) end
  before = snapshot()
  vim.fn.writefile({"rewritten on disk"}, path)
]]

T["open keeps unsaved changes when the file changed on disk"] = function()
  child.lua([[api.open({file=path}); a.nvim_set_current_line("unsaved")]])
  child.lua(change_on_disk)
  child.lua([[api.open({file=path,line=3})]])
  eq(child.lua_get("a.nvim_buf_get_lines(0,0,-1,true)"), { "unsaved", "  return 1", "end" })
  eq(child.lua_get("vim.bo.modified"), true)
  eq(child.lua_get("handlers()"), 0)
end

T["open checks the line after autoread reloaded the file"] = function()
  child.lua("vim.o.autoread = true")
  child.lua(change_on_disk)
  child.lua("vim.cmd('enew'); before = snapshot()")
  eq(child.lua_get([[rpc.dispatch("open", {file=path,line=3}).error.code]]), "INVALID_ARGS")
  eq(child.lua_get("snapshot()"), child.lua_get("before"))
  eq(child.lua_get("api.open({file=path,line=1}).line"), 1)
  eq(child.lua_get("a.nvim_get_current_line()"), "rewritten on disk")
end

for _, hidden in ipairs({ true, false }) do
  T["open keeps the buffer without autoread, hidden=" .. tostring(hidden)] = function()
    child.lua("vim.o.autoread = false")
    child.lua(change_on_disk)
    if hidden then
      child.lua("vim.cmd('enew')")
    end
    eq(child.lua_get("api.open({file=path,line=3}).line"), 3)
    eq(child.lua_get("a.nvim_buf_line_count(0)"), 3)
    eq(child.lua_get("handlers()"), 0)
  end
end

for _, event in ipairs({ "BufReadPost", "BufEnter" }) do
  T["open succeeds when a user's " .. event .. " autocmd raises"] = function()
    child.lua(([[
      a.nvim_create_autocmd("%s", {callback = function() error("boom") end})
      result = rpc.dispatch("open", {file=path,line=2})
    ]]):format(event))
    eq(child.lua_get("result.ok"), true)
    eq(child.lua_get("a.nvim_buf_get_name(0) == path"), true)
    eq(child.lua_get("state.current.buf == a.nvim_get_current_buf()"), true)
    eq(child.lua_get("#snapshot().marks > 0"), true)
  end
end

T["read_range does not mistake foo.tsx for foo.ts"] = function()
  child.lua([[
    vim.fn.writefile({"ts"}, dir .. "/foo.ts")
    vim.fn.writefile({"tsx"}, dir .. "/foo.tsx")
    api.open({file=dir .. "/foo.tsx"})
  ]])
  local read = [[api.read_range({file=dir .. "/foo.ts",start=1,["end"]=1}).lines]]
  eq(child.lua_get(read), { "ts" })
  child.lua([[api.open({file=dir .. "/foo.ts"}); a.nvim_set_current_line("unsaved")]])
  eq(child.lua_get(read), { "unsaved" })
end

T["read_range finds an unsaved buffer whose path has brackets"] = function()
  child.lua([[
    name = dir .. "/[id].ts"
    vim.fn.writefile({"disk"}, name)
    api.open({file=name})
    a.nvim_set_current_line("unsaved")
  ]])
  eq(child.lua_get([[api.read_range({file=name,start=1,["end"]=1}).lines]]), { "unsaved" })
end

T["read_range finds an unsaved buffer through a symlinked directory"] = function()
  child.lua([[
    link = vim.fn.tempname()
    vim.uv.fs_symlink(dir, link)
    api.open({file=path})
    a.nvim_set_current_line("unsaved")
  ]])
  eq(
    child.lua_get([[api.read_range({file=link .. "/sample file.lua",start=1,["end"]=1}).lines]]),
    { "unsaved" }
  )
end

T["read_range finds an unsaved buffer through a hard link"] = function()
  child.lua([[
    link = dir .. "/link.lua"
    vim.uv.fs_link(path, link)
    api.open({file=path})
    a.nvim_set_current_line("unsaved")
  ]])
  eq(child.lua_get([[api.read_range({file=link,start=1,["end"]=1}).lines]]), { "unsaved" })
end

for _, method in ipairs({ "open", "read_range" }) do
  T[method .. " follows a symlink before going up with .."] = function()
    child.lua([[
      vim.fn.mkdir(dir .. "/outside/src", "p")
      vim.fn.mkdir(dir .. "/project")
      vim.uv.fs_symlink(dir .. "/outside/src", dir .. "/project/link")
      vim.fn.writefile({"outside"}, dir .. "/outside/main.lua")
      vim.fn.writefile({"project"}, dir .. "/project/main.lua")
      vim.cmd("cd " .. vim.fn.fnameescape(dir .. "/project"))
    ]])
    eq(
      child.lua_get(('api.%s({file="link/../main.lua",start=1,["end"]=1}).file'):format(method)),
      child.lua_get([[dir .. "/outside/main.lua"]])
    )
  end
end

T["a missing file behind a symlink and .. is not replaced by another"] = function()
  child.lua([[
    vim.fn.mkdir(dir .. "/outside/src", "p")
    vim.fn.mkdir(dir .. "/project")
    vim.uv.fs_symlink(dir .. "/outside/src", dir .. "/project/link")
    vim.fn.writefile({"project"}, dir .. "/project/main.lua")
  ]])
  eq(
    child.lua_get([[rpc.dispatch("open", {file=dir .. "/project/link/../main.lua"}).error.code]]),
    "FILE_NOT_FOUND"
  )
end

T["a failed open creates no buffer"] = function()
  child.lua([[
    before = a.nvim_list_bufs()
    result = rpc.dispatch("open", {file=path,line=9})
  ]])
  eq(child.lua_get("result.error.code"), "INVALID_ARGS")
  eq(child.lua_get("vim.deep_equal(a.nvim_list_bufs(), before)"), true)
end

T["read_range returns the same CRLF lines before and after opening"] = function()
  child.lua([[
    vim.fn.writefile({"one\r", "two\r"}, path)
    function read() return api.read_range({file=path,start=1,["end"]=2}).lines end
  ]])
  eq(child.lua_get("read()"), { "one", "two" })
  child.lua("api.open({file=path})")
  eq(child.lua_get("read()"), { "one", "two" })
end

T["open centers a line just below the window"] = function()
  child.lua([[
    vim.fn.writefile(vim.fn["repeat"]({"  x"}, 200), path)
    api.open({file=path})
    height = a.nvim_win_get_height(0)
    line = height + 1
    api.open({file=path,line=line})
  ]])
  eq(child.lua_get("a.nvim_win_get_cursor(0)"), { child.lua_get("line"), 2 })
  local offset = child.lua_get("math.abs(vim.fn.winline() - height / 2)")
  eq(offset <= 1, true)
end

T["get_location tracks overlapping ranges in request order"] = function()
  child.lua([[
    api.open({file=path})
    api.focus({ranges={{start=2,["end"]=3},{start=1,["end"]=2},{start=2}}})
    a.nvim_buf_set_lines(0,0,0,true,{"above"})
  ]])
  eq(child.lua_get("api.get_location({}).focus.ranges"), {
    { start = 3, ["end"] = 4 },
    { start = 2, ["end"] = 3 },
    { start = 3, ["end"] = 3 },
  })
end

T["get_location keeps the focus through replacement and undo"] = function()
  child.lua("api.open({file=path,line=2})")
  child.api.nvim_buf_set_lines(0, 1, 2, true, { "new" })
  local expected = { { start = 2, ["end"] = 2 } }
  eq(child.lua_get("api.get_location({}).focus.ranges"), expected)
  child.cmd("undo")
  eq(child.lua_get("api.get_location({}).focus.ranges"), expected)
  eq(child.api.nvim_buf_get_lines(0, 1, 2, true), { "  return 1" })
end

for name, case in pairs({
  ["a single line"] = { 3, 3, 3 },
  ["the first line"] = { 2, 4, 2 },
  ["the last line"] = { 2, 4, 4 },
}) do
  T["undo brings the focus back after deleting " .. name] = function()
    child.lua(
      [[
        local first, last, line = ...
        a.nvim_buf_set_lines(0,0,-1,true,{"1","2","3","4","5","6"})
        local function close_undo_block() vim.o.undolevels=vim.o.undolevels end
        close_undo_block()
        api.focus({ranges={{start=first,["end"]=last}}})
        a.nvim_win_set_cursor(0,{line,0})
        vim.cmd("normal! dd")
        close_undo_block()
        vim.cmd("normal! ggOabove")
        vim.cmd("normal! u")
        vim.cmd("normal! u")
      ]],
      case
    )
    eq(
      child.lua_get("api.get_location({}).focus.ranges"),
      { { start = case[1], ["end"] = case[2] } }
    )
  end
end

for name, case in pairs({
  ["joining the focused line"] = { 2, 2, { "2GJ" } },
  ["joining the focused line to the one above"] = { 3, 3, { "2GJ" } },
  ["deleting and then typing several lines"] = { 3, 3, { "3Gdd", "oa\rb" } },
  ["a macro of several edits"] = { 3, 4, { "ggOx\27jjdd" } },
}) do
  T["undo and redo restore the focus after " .. name] = function()
    child.lua(
      [[
        local first, last, edits = ...
        a.nvim_buf_set_lines(0,0,-1,true,{"1","2","3","4","5","6"})
        vim.o.undolevels=vim.o.undolevels
        api.focus({ranges={{start=first,["end"]=last}}})
        ranges=function() return api.get_location({}).focus.ranges end
      ]],
      case
    )
    for _, edit in ipairs(case[3]) do
      child.lua([[vim.cmd("normal! " .. ...); vim.o.undolevels=vim.o.undolevels]], { edit })
    end
    local after = child.lua_get("ranges()")
    child.cmd("silent undo " .. child.lua_get("vim.fn.changenr()") - #case[3])
    eq(child.lua_get("ranges()"), { { start = case[1], ["end"] = case[2] } })
    child.lua([[vim.cmd("silent undo " .. vim.fn.undotree().seq_last)]])
    eq(child.lua_get("ranges()"), after)
  end
end

T["several undos or redos at once restore the focus"] = function()
  child.lua([[
    function block() vim.o.undolevels=vim.o.undolevels end
    a.nvim_buf_set_lines(0,0,-1,true,{"1","2","3","4"})
    block()
    vim.cmd("normal! Gox")
    block()
    api.focus({ranges={{start=3}}})
    vim.cmd("normal! ggOa")
    block()
    vim.cmd("normal! ggOb")
    block()
  ]])
  local line = "api.get_location({}).focus.ranges[1].start"
  eq(child.lua_get(line), 5)
  for _ = 1, 2 do
    child.type_keys("2u")
    eq(child.lua_get(line), 3)
    child.type_keys("2<C-r>")
    eq(child.lua_get(line), 5)
  end
  -- Past the state in which the focus was set.
  child.type_keys("3u")
  child.type_keys("3<C-r>")
  eq(child.lua_get(line), 5)
  child.type_keys("2u")
  eq(child.lua_get(line), 3)
end

T["a reload while the focus is elsewhere does not track the buffer twice"] = function()
  child.lua([[
    vim.o.autoread=true
    local one, two = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.writefile({"1","2","3","4","5"},one)
    vim.fn.writefile({"x"},two)
    api.open({file=one,line=3})
    api.open({file=two,line=1})
    vim.fn.writefile({"1","2","3","4","5","6"},one)
    vim.uv.fs_utime(one,1,1)
    api.open({file=one,line=3})
    a.nvim_buf_set_lines(0,0,0,true,{"above"})
  ]])
  eq(child.lua_get("api.get_location({}).focus.ranges"), { { start = 4, ["end"] = 4 } })
end

T["get_location clamps the focus after a shorter reload"] = function()
  child.lua([[
    api.open({file=path,line=3})
    vim.fn.writefile({"one","two"}, path)
    vim.cmd("edit!")
  ]])
  eq(child.lua_get("api.get_location({}).focus.ranges"), { { start = 2, ["end"] = 2 } })
  child.api.nvim_buf_set_lines(0, 0, 0, true, { "above" })
  eq(child.lua_get("api.get_location({}).focus.ranges"), { { start = 3, ["end"] = 3 } })
end

T["get_location tracks the focus in a hidden buffer"] = function()
  child.lua([[
    api.open({file=path,line=3})
    vim.cmd("enew")
    a.nvim_buf_set_lines(state.current.buf,0,1,true,{})
  ]])
  eq(child.lua_get("api.get_location({}).focus.ranges"), { { start = 2, ["end"] = 2 } })
end

T["open reports the file pinned in the target window"] = function()
  child.lua([[
    api.open({file=path})
    vim.wo.winfixbuf = true
    vim.cmd("new")
    vim.wo.winfixbuf = false
    vim.fn.writefile({"another"}, path .. ".other")
    err = rpc.dispatch("open",{file=path .. ".other"}).error
  ]])
  eq(child.lua_get("err.code"), "WINDOW_FIXED")
  for _, part in ipairs({ child.lua_get("path"), "Close", "unset 'winfixbuf'" }) do
    eq(child.lua_get("err.message:find(..., 1, true) ~= nil", { part }), true)
  end
end

T["open rejects a switch before adding a buffer or changing focus"] = function()
  child.lua([[
    api.open({file=path,line=2})
    vim.wo.winfixbuf = true
    vim.fn.writefile({"another"}, path .. ".other")
    before = snapshot()
    rpc.dispatch("open",{file=path .. ".other"})
  ]])
  eq(child.lua_get("vim.deep_equal(snapshot(), before)"), true)
  eq(child.lua_get([[vim.fn.bufnr(path .. ".other")]]), -1)
end

T["a pinned window rejects a switch before checking the other buffer on disk"] = function()
  child.lua([[
    vim.o.autoread = true
    api.open({file=path})
    other = a.nvim_get_current_buf()
    vim.cmd("enew")
    vim.wo.winfixbuf = true
    vim.fn.writefile({"rewritten on disk"}, path)
    err = rpc.dispatch("open",{file=path}).error
  ]])
  eq(child.lua_get("err.code"), "WINDOW_FIXED")
  eq(child.lua_get("a.nvim_buf_get_lines(other,0,1,true)"), { "function sample()" })
end

T["a pinned window rejects a switch before reading the file"] = function()
  child.lua("vim.wo.winfixbuf = true")
  eq(child.lua_get([[rpc.dispatch("open",{file=path..".missing"}).error.code]]), "WINDOW_FIXED")
end

T["open can focus another line in the pinned buffer"] = function()
  child.lua([[api.open({file=path}); vim.wo.winfixbuf=true]])
  eq(child.lua_get("api.open({file=path,line=3}).line"), 3)
end

local capture_notifications = [[
  notices = {}
  vim.notify = function(message, level) table.insert(notices, {message,level}) end
]]

T["open schedules one warning per disk conflict"] = function()
  child.lua(capture_notifications)
  child.lua([[api.open({file=path}); a.nvim_set_current_line("unsaved")]])
  child.lua(change_on_disk)
  child.lua([[
    api.open({file=path})
    api.open({file=path})
    immediate = #notices
  ]])
  eq(child.lua_get("immediate"), 0)
  eq(child.lua_get("#notices"), 1)
  eq(child.lua_get("notices[1][2] == vim.log.levels.WARN"), true)
  eq(child.lua_get('notices[1][1]:find("changed on disk", 1, true) ~= nil'), true)
end

T["open does not warn for unsaved changes alone"] = function()
  child.lua(capture_notifications)
  child.lua([[api.open({file=path}); a.nvim_set_current_line("draft"); api.open({file=path})]])
  eq(child.lua_get("#notices"), 0)
end

T["open does not warn for an unmodified buffer without autoread"] = function()
  child.lua(capture_notifications)
  child.lua("vim.o.autoread=false")
  child.lua(change_on_disk)
  child.lua("api.open({file=path})")
  eq(child.lua_get("#notices"), 0)
end

T["a conflict notice with cmdheight=0 does not wait for Enter"] = function()
  child.lua([[vim.o.cmdheight=0; api.open({file=path}); a.nvim_set_current_line("unsaved")]])
  child.lua(change_on_disk)
  child.lua_notify([[api.open({file=path})]])
  vim.uv.sleep(100)
  eq(child.api.nvim_get_mode().blocking, false)
  eq(child.cmd_capture("messages"):find("changed on disk", 1, true) ~= nil, true)
end

T["a long file name in the notice does not make Neovim wait"] = function()
  child.o.columns, child.o.lines = 60, 20
  child.lua(
    [[path = dir .. "/" .. ("long"):rep(20) .. ".lua"; vim.fn.writefile({"1","2","3"}, path)]]
  )
  child.lua([[api.open({file=path}); a.nvim_set_current_line("unsaved")]])
  child.lua(change_on_disk)
  child.lua_notify([[api.open({file=path})]])
  vim.uv.sleep(100)
  eq(child.api.nvim_get_mode().blocking, false)
  eq(child.cmd_capture("messages"):find("changed on disk", 1, true) ~= nil, true)
end

T["read_range accepts CP932 characters with several byte sequences"] = function()
  child.lua([[
    vim.o.fileencodings = "ucs-bom,utf-8,cp932,latin1"
    local f = io.open(path, "wb")
    f:write("\250\74 \237\64 \135\144?\n")
    f:close()
    function read() return api.read_range({file=path,start=1,["end"]=1}).lines end
    closed = read()
    api.open({file=path})
  ]])
  eq(child.lua_get("closed"), child.lua_get("read()"))
  eq(child.lua_get("vim.bo.fileencoding"), "cp932")
end

T["read_range keeps the carriage returns of mixed line endings"] = function()
  child.lua([[
    local f = io.open(path, "wb")
    f:write("a\r\nb\n")
    f:close()
  ]])
  eq(child.lua_get([[api.read_range({file=path,start=1,["end"]=2}).lines]]), { "a\r", "b" })
end

for _, encoding in ipairs({ "cp932", "euc-jp" }) do
  T["read_range matches Neovim for " .. encoding] = function()
    child.lua(
      [[
      local encoding = ...
      vim.o.fileencodings = "ucs-bom,utf-8,default," .. encoding .. ",latin1"
      vim.fn.writefile({"ASCII",vim.iconv("日本語","utf-8",encoding)}, path)
      result = api.read_range({file=path,start=1,["end"]=2})
    ]],
      { encoding }
    )
    eq(child.lua_get("result.lines"), { "ASCII", "日本語" })
    eq(child.lua_get("vim.fn.bufnr(path)"), -1)
    child.lua("api.open({file=path})")
    eq(child.lua_get("result.lines"), child.lua_get("a.nvim_buf_get_lines(0,0,-1,true)"))
  end
end

local function read_bytes(encodings, bytes)
  return child.lua(
    [[
    local encodings, bytes = ...
    vim.o.fileencodings = encodings
    local file = assert(io.open(path,"wb"))
    file:write(bytes)
    file:close()
    return api.read_range({file=path,start=1,["end"]=5}).lines
  ]],
    { encodings, bytes }
  )
end

T["read_range respects encoding order even for valid UTF-8"] = function()
  eq(read_bytes("ucs-bom,latin1,utf-8", "é"), { "Ã©" })
end

T["read_range skips a lossy conversion"] = function()
  eq(read_bytes("cp932,latin1", "\129"), { "\194\129" })
end

T["read_range decodes UTF-16 before splitting lines"] = function()
  eq(read_bytes("ucs-bom,utf-8", "\255\254a\0\n\0b\0\n\0"), { "a", "b" })
end

T["read_range removes a UTF-8 BOM"] = function()
  eq(read_bytes("ucs-bom,utf-8", "\239\187\191日本語"), { "日本語" })
end

for encoding, bytes in pairs({
  ["utf-16le"] = "\255\254a\0\n\0",
  ["utf-16be"] = "\254\255\0a\0\n",
  ["utf-32le"] = "\255\254\0\0a\0\0\0\n\0\0\0",
  ["utf-32be"] = "\0\0\254\255\0\0\0a\0\0\0\n",
}) do
  T["read_range strips a matching BOM for explicit " .. encoding] = function()
    eq(read_bytes(encoding .. ",latin1", bytes), { "a" })
  end
end

T["read_range preserves a final CR without LF"] = function()
  eq(read_bytes("utf-8", "a\r\nb\r"), { "a", "b\r" })
  child.lua("api.open({file=path})")
  eq(child.lua_get([[api.read_range({start=1,["end"]=2}).lines]]), { "a", "b\r" })
end

for name, case in pairs({
  surrogate = { "日本語\237\160\128ok", "日本語�ok" },
  ["surrogate at the end"] = { "日本語\237\160\128", "日本語�" },
  ["cut-off character"] = { "日本語\227\129", "日本語??" },
  ["cut-off surrogate"] = { "日本語\237\160", "日本語??" },
}) do
  T["read_range replaces a " .. name .. " before and after opening"] = function()
    local expected = { case[2] }
    eq(read_bytes("utf-8,latin1", case[1]), expected)
    child.lua("api.open({file=path})")
    eq(child.lua_get([[api.read_range({file=path,start=1,["end"]=1}).lines]]), expected)
  end
end

T["read_range sanitizes invalid bytes in an edited buffer"] = function()
  child.lua([[a.nvim_set_current_line("a\255b\230x")]])
  eq(child.lua_get([[api.read_range({start=1,["end"]=1}).lines]]), { "a�b�x" })
end

T["read_range accepts valid four-byte UTF-8"] = function()
  eq(read_bytes("utf-8", "😀"), { "😀" })
end

for name, bytes in pairs({
  overlong = "\192\128",
  out_of_range = "\244\144\128\128",
  bad_continuation = "\230ab",
}) do
  T["read_range falls back to latin1 for " .. name .. " UTF-8"] = function()
    eq(read_bytes("utf-8", bytes), { vim.iconv(bytes, "latin1", "utf-8") })
  end
end

return T

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        a = vim.api
        api = require("explore_with_ai.api")
        rpc = require("explore_with_ai.rpc")
        state = require("explore_with_ai.state")
        dir = vim.fn.tempname()
        vim.fn.mkdir(dir)
        dir = vim.fn.resolve(dir)
        vim.cmd.cd(vim.fn.fnameescape(dir))
        vim.o.swapfile = false
        vim.cmd("filetype on")
        vim.fn.writefile({"-- caller", "日本😀 foo()", "foo(foo())"}, "caller")
        vim.fn.writefile({"-- target", "function foo()", "  bar()", "end", "-- tail"}, "target.lua")
        vim.fn.writefile({"function bar() end"}, "other.lua")
        vim.cmd.edit("caller")
        caller = a.nvim_get_current_buf()
        a.nvim_win_set_cursor(0,{2,0})
        function loc(file, line, col)
          local pos = {line=line-1,character=col or 0}
          return {uri=vim.uri_from_fname(dir.."/"..file),range={start=pos,["end"]=pos}}
        end
        answer = loc("target.lua",2,9)
        function start(opts)
          opts = opts or {}
          local caps = opts.caps or {definitionProvider=true,referencesProvider=true}
          caps.positionEncoding = opts.encoding or "utf-16"
          local id = assert(vim.lsp.start({
            name = opts.name or "fake",
            cmd = function(dispatchers)
              local closed = false
              local seq = 0
              local function close()
                if not closed then
                  closed = true
                  dispatchers.on_exit(0,0)
                end
              end
              return {
                is_closing = function() return closed end,
                terminate = close,
                notify = function(method)
                  if method == "exit" then close() end
                  return true
                end,
                request = function(method,params,reply,done)
                  seq = seq + 1
                  local n = seq
                  local function send(err,result)
                    vim.schedule(function()
                      reply(err,result,n)
                      if done then done(n) end
                    end)
                  end
                  if method == "initialize" then
                    send(nil,{capabilities=caps})
                  elseif method == "shutdown" then
                    send(nil,nil)
                  else
                    last = {method=method,params=params,name=opts.name}
                    if opts.stop then close(); return false end
                    if not opts.silent then send(opts.err,answer) end
                  end
                  return true,n
                end,
              }
            end,
          }))
          assert(vim.wait(1000,function()
            local client = vim.lsp.get_client_by_id(id)
            return client and client.initialized and vim.lsp.buf_is_attached(0,id)
          end))
          return id
        end
        function step()
          return rpc.dispatch("step_in",{symbol="foo"})
        end
        function snapshot()
          local ns = require("explore_with_ai.core.focus").ns
          return {state=vim.deepcopy(state),buf=a.nvim_get_current_buf(),view=vim.fn.winsaveview(),
            marks=a.nvim_buf_get_extmarks(0,ns,0,-1,{details=true}), jumps=vim.fn.getjumplist()}
        end
        function history()
          return {vim.bo.modified,vim.fn.undotree().seq_last}
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["a Location opens and focuses just the named function"] = function()
  child.lua([[start()]])
  eq(child.lua_get("step().result"), {
    file = "target.lua",
    line = 2,
    col = 10,
    symbol = "foo",
    depth = 1,
    start = 2,
    ["end"] = 4,
    total = 5,
    lines = { "function foo()", "  bar()", "end" },
  })
  eq(
    child.lua_get("api.get_location({}).focus"),
    { file = "target.lua", ranges = { { start = 2, ["end"] = 4 } } }
  )
end

T["Location arrays discard duplicates"] = function()
  child.lua([[start(); answer={answer,vim.deepcopy(answer)}]])
  eq(child.lua_get("step().result.file"), "target.lua")
end

T["LocationLink uses the selection range"] = function()
  child.lua([[start(); answer={{targetUri=answer.uri,targetRange=loc("target.lua",1).range,
    targetSelectionRange=answer.range}}]])
  eq(child.lua_get("step().result.col"), 10)
end

T["ambiguous results include every distinct candidate and its text"] = function()
  child.lua([[start(); answer={answer,answer,loc("other.lua",1),loc("target.lua",2,10)}
    before=snapshot(); res=step()]])
  eq(child.lua_get("res.error.code"), "AMBIGUOUS")
  eq(child.lua_get("res.error.data.candidates"), {
    { file = "target.lua", line = 2, text = "function foo()" },
    { file = "other.lua", line = 1, text = "function bar() end" },
    { file = "target.lua", line = 2, text = "function foo()" },
  })
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

for name, case in pairs({
  ["no client"] = { "", "NO_LSP" },
  ["unsupported method"] = { "start({caps={referencesProvider=true}})", "NO_LSP" },
  ["no definition"] = { "start(); answer=vim.NIL", "NO_DEFINITION" },
  ["empty list"] = { "start(); answer={}", "NO_DEFINITION" },
  ["virtual URI"] = { 'start(); answer.uri="untitled:foo"', "NO_DEFINITION" },
  ["stopped client"] = { "start({stop=true})", "INTERNAL" },
  ["missing file"] = { 'start(); answer=loc("missing",1)', "FILE_NOT_FOUND" },
  ["directory"] = { 'start(); answer=loc(".",1)', "FILE_NOT_FOUND" },
  ["past EOF"] = { 'start(); answer=loc("target.lua",6)', "INVALID_ARGS" },
  ["unreadable file"] = { 'start(); vim.fn.setfperm("target.lua","---------")', "FILE_NOT_FOUND" },
}) do
  T[name .. " leaves the caller intact"] = function()
    child.lua(case[1])
    child.lua([[api.focus({ranges={{start=2,symbol="foo"}}}); before=snapshot(); res=step()]])
    eq(child.lua_get("res.error.code"), case[2])
    eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
  end
end

T["server errors retain the message"] = function()
  child.lua([[start({err={code=-32603,message="index broken"}}); res=step()]])
  eq(child.lua_get("res.error.code"), "INTERNAL")
  eq(child.lua_get([[res.error.message:find("index broken",1,true) ~= nil]]), true)
end

T["timeout does not retry another client"] = function()
  child.lua([[
    require("explore_with_ai").setup({lsp_timeout_ms=30})
    start({silent=true,name="first"})
    start({name="second"})
    local now=vim.uv.hrtime()
    res=step()
    elapsed=(vim.uv.hrtime()-now)/1e6
  ]])
  eq(child.lua_get("res.error.code"), "LSP_TIMEOUT")
  eq(child.lua_get("last.name"), "first")
  eq(child.lua_get("elapsed < 500"), true)
end

for encoding, offset in pairs({ ["utf-8"] = 11, ["utf-16"] = 5, ["utf-32"] = 4 }) do
  T[encoding .. " converts both call and definition columns"] = function()
    child.lua(
      [[
      start({encoding=...})
      answer=loc("caller",2,select(2,...))
      res=step()
    ]],
      { encoding, offset }
    )
    eq(child.lua_get("last.params.position"), { line = 1, character = offset })
    eq(child.lua_get("res.result.col"), 12)
  end
end

T["occurrence counts across focus ranges in their given order"] = function()
  child.lua([[start(); api.focus({ranges={{start=3},{start=2}}})
    api.references({symbol="foo",occurrence=3})]])
  eq(child.lua_get("last.params.position"), { line = 1, character = 5 })
end

T["explicit line overrides focus"] = function()
  child.lua([[start(); api.focus({ranges={{start=2}}})
    api.references({symbol="foo",line=3,occurrence=2})]])
  eq(child.lua_get("last.params.position"), { line = 2, character = 4 })
end

T["missing occurrence reports the count before requesting"] = function()
  child.lua([[start(); res=rpc.dispatch("step_in",{symbol="foo",line=3,occurrence=3})]])
  eq(child.lua_get("res.error.code"), "SYMBOL_NOT_FOUND")
  eq(child.lua_get("res.error.data.found"), 2)
  eq(child.lua_get("last==nil"), true)
end

T["references exclude declarations and never move"] = function()
  child.lua([[start(); answer={loc("target.lua",3),loc("caller",3),loc("caller",2),loc("caller",2)}
    answer[5]={uri="zipfile:///a",range=answer[1].range}
    api.get_location({}); before=snapshot()
    res=rpc.dispatch("references",{symbol="foo"})]])
  eq(child.lua_get("res.result"), {
    total = 3,
    references = {
      { file = "caller", line = 2, text = "日本😀 foo()" },
      { file = "caller", line = 3, text = "foo(foo())" },
      { file = "target.lua", line = 3, text = "  bar()" },
    },
  })
  eq(child.lua_get("last.method"), "textDocument/references")
  eq(child.lua_get("last.params.context.includeDeclaration"), false)
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["references can be empty"] = function()
  child.lua([[start(); answer=vim.NIL]])
  eq(child.lua_get([[api.references({symbol="foo"})]]), { references = {}, total = 0 })
end

T["references sort before truncating and keep the full count"] = function()
  child.lua([[start(); answer={}
    vim.fn.writefile(vim.fn.range(1,105),"many")
    for i=105,1,-1 do table.insert(answer,loc("many",i)) end
    res=api.references({symbol="foo"})]])
  eq(child.lua_get("{#res.references,res.total,res.references[100].line}"), { 100, 105, 100 })
end

T["two steps restore each call site, scroll and focus"] = function()
  child.lua([[
    start()
    function pad()
      a.nvim_buf_set_lines(0,0,0,false,vim.fn["repeat"]({"--"},50))
      a.nvim_buf_set_lines(0,-1,-1,false,vim.fn["repeat"]({"--"},50))
    end
    pad()
    api.focus({ranges={{start=52,symbol="foo"},{start=53}}})
    vim.fn.winrestview({lnum=52,col=0,topline=47})
    first=vim.fn.winsaveview().topline
    api.step_in({symbol="foo"})
    pad()
    start({name="next"})
    api.focus({ranges={{start=52,["end"]=54,symbol="bar"}}})
    vim.fn.winrestview({lnum=53,col=0,topline=49})
    second=vim.fn.winsaveview().topline
    answer=loc("other.lua",1,9)
    api.step_in({symbol="bar"})
  ]])
  eq(child.lua_get("api.get_location({}).depth"), 2)
  eq(child.lua_get([[rpc.dispatch("step_out").result]]), {
    file = "target.lua",
    line = 53,
    col = 3,
    depth = 1,
    symbol = "foo",
    focus = { file = "target.lua", ranges = { { start = 52, ["end"] = 54 } } },
  })
  eq(child.lua_get("vim.fn.winsaveview().topline"), child.lua_get("second"))
  eq(child.lua_get("api.step_out({})"), {
    file = "caller",
    line = 52,
    col = 12,
    depth = 0,
    focus = {
      file = "caller",
      ranges = { { start = 52, ["end"] = 52 }, { start = 53, ["end"] = 53 } },
    },
  })
  eq(child.lua_get("vim.fn.winsaveview().topline"), child.lua_get("first"))
end

T["inserting above the call shifts the saved cursor and word marks"] = function()
  child.lua([[
    start()
    api.focus({ranges={{start=2,["end"]=3,symbol="foo"}}})
    api.step_in({symbol="foo"})
    a.nvim_buf_set_lines(caller,1,1,false,{"new"})
    back=api.step_out({})
  ]])
  eq(child.lua_get("{back.line,back.col}"), { 3, 12 })
  eq(child.lua_get("state.current.ranges"), {
    { start = 3, ["end"] = 4, words = { { 3, 11, 14 }, { 4, 0, 3 }, { 4, 4, 7 } } },
  })
  eq(
    child.lua_get(
      [[a.nvim_buf_get_extmarks(caller,a.nvim_get_namespaces().explore_with_ai_stack,0,-1,{})]]
    ),
    {}
  )
end

T["a caller unloaded from memory is reopened with its saved focus"] = function()
  child.lua([[
    start()
    api.focus({ranges={{start=2,symbol="foo"}}})
    api.step_in({symbol="foo"})
    a.nvim_buf_delete(caller,{unload=true})
    back=api.step_out({})
  ]])
  eq(child.lua_get("{back.file,back.line,back.col}"), { "caller", 2, 12 })
  eq(child.lua_get("state.current.ranges[1].words"), { { 2, 11, 14 } })
end

T["a missing unloaded caller discards only that frame"] = function()
  child.lua([[
    start()
    api.step_in({symbol="foo"})
    local middle=a.nvim_get_current_buf()
    start({name="middle"})
    answer=loc("other.lua",1,9)
    api.step_in({symbol="bar"})
    a.nvim_buf_delete(middle,{force=true})
    vim.fn.delete("target.lua")
  ]])
  eq(child.lua_get([[rpc.dispatch("step_out").error.code]]), "FILE_NOT_FOUND")
  eq(child.lua_get("api.get_location({}).depth"), 1)
  eq(child.lua_get("api.step_out({}).file"), "caller")
end

T["an empty stack leaves the current window alone"] = function()
  child.lua([[before=snapshot()]])
  eq(child.lua_get([[rpc.dispatch("step_out").error.code]]), "STACK_EMPTY")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["a same-file jump restores the selected occurrence without focus"] = function()
  child.lua([[start(); answer=loc("caller",2,5)
    api.step_in({symbol="foo",line=3,occurrence=2})]])
  eq(child.lua_get("api.step_out({})"), { file = "caller", line = 3, col = 5, depth = 0 })
  eq(child.lua_get("state.current==nil"), true)
end

T["recursive steps keep independent frames in the same buffer"] = function()
  child.lua([[
    api.open({file="target.lua"})
    a.nvim_buf_set_lines(0,2,3,false,{"  foo()"})
    start()
    api.step_in({symbol="foo",line=3})
    api.step_in({symbol="foo",line=3})
    api.step_out({})
    a.nvim_buf_set_lines(0,0,0,false,{"--"})
  ]])
  eq(child.lua_get("api.get_location({}).depth"), 1)
  eq(child.lua_get("api.step_out({}).line"), 4)
end

T["stepping leaves both buffers listed with no edits or undo entries"] = function()
  child.lua([[
    start()
    api.step_in({symbol="foo"})
    dest=a.nvim_get_current_buf()
    api.step_out({})
  ]])
  eq(child.lua_get("history()"), { false, 0 })
  eq(child.lua_get("a.nvim_buf_call(dest,history)"), { false, 0 })
  eq(child.lua_get("vim.bo[dest].buflisted and vim.bo[caller].buflisted"), true)
end

T["long definitions paginate without shortening focus"] = function()
  child.lua([[
    local lines=vim.fn["repeat"]({"  --"},501)
    table.insert(lines,1,"function foo()")
    table.insert(lines,"end")
    vim.fn.writefile(lines,"target.lua")
    start()
    answer=loc("target.lua",1,9)
    res=api.step_in({symbol="foo"})
  ]])
  eq(child.lua_get([[{#res.lines,res["end"],res.next,res.total}]]), { 500, 500, 501, 503 })
  eq(child.lua_get([[api.get_location({}).focus.ranges[1]["end"] ]]), 503)
end

T["open with a symbol positions the cursor on that word"] = function()
  eq(child.lua_get([[api.open({file="target.lua",line=2,symbol="foo"}).col]]), 10)
end

T["open validates its symbol before switching buffers"] = function()
  child.lua([[before=snapshot(); res=rpc.dispatch("open",{file="target.lua",line=3,symbol="foo"})]])
  eq(child.lua_get("res.error.code"), "SYMBOL_NOT_FOUND")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["open without a line finds the first matching word in the file"] = function()
  eq(child.lua_get([[api.open({file="target.lua",symbol="bar"}).line]]), 3)
end

T["references select the first client supporting references"] = function()
  child.lua([[
    start({name="definition only",caps={definitionProvider=true}})
    start({name="references",caps={referencesProvider=true}})
    api.references({symbol="foo"})
  ]])
  eq(child.lua_get("last.name"), "references")
end

T["references use unsaved text without opening result files"] = function()
  child.lua([[
    start()
    a.nvim_buf_set_lines(caller,0,1,false,{"unsaved"})
    answer={loc("caller",1),loc("other.lua",1)}
    before=a.nvim_list_bufs()
    res=api.references({symbol="foo",line=2})
  ]])
  eq(child.lua_get("res.references[1].text"), "unsaved")
  eq(child.lua_get("a.nvim_list_bufs()"), child.lua_get("before"))
end

T["foreign focus falls back to the cursor line in the target window"] = function()
  child.lua([[
    api.focus({ranges={{start=1}}})
    vim.cmd.edit("target.lua")
    start()
    a.nvim_win_set_cursor(0,{2,0})
    api.references({symbol="foo"})
  ]])
  eq(child.lua_get("last.params.position"), { line = 1, character = 9 })
end

T["a loaded caller survives deletion of its file"] = function()
  child.lua([[
    start()
    api.step_in({symbol="foo"})
    vim.fn.delete("caller")
  ]])
  eq(child.lua_get("api.step_out({}).file"), "caller")
end

T["a failed nested lookup keeps the previous frame"] = function()
  child.lua([[
    start()
    api.step_in({symbol="foo"})
    start({name="nested"})
    answer=loc("missing",1)
    before=snapshot()
    res=rpc.dispatch("step_in",{symbol="bar"})
  ]])
  eq(child.lua_get("res.error.code"), "FILE_NOT_FOUND")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
  eq(child.lua_get("api.step_out({}).file"), "caller")
end

T["stepping stays in the pinned window"] = function()
  child.lua([[
    start()
    api.get_location({})
    vim.cmd("new")
    other=a.nvim_get_current_win()
    blank=a.nvim_get_current_buf()
    dest=api.step_in({symbol="foo"})
  ]])
  eq(child.lua_get("dest.file"), "target.lua")
  eq(child.lua_get("a.nvim_get_current_buf()==blank"), true)
  eq(child.lua_get("api.step_out({}).col"), 12)
  eq(child.lua_get("a.nvim_get_current_win()==other"), true)
end

T["the jump list records the original cursor once"] = function()
  child.lua([[start(); vim.cmd("clearjumps"); api.step_in({symbol="foo"})]])
  eq(child.lua_get("vim.fn.getjumplist()[1]"), {
    { bufnr = child.lua_get("caller"), lnum = 2, col = 0, coladd = 0 },
  })
end

T["reusing a reloaded caller does not overwrite the older return position"] = function()
  child.lua([[
    start()
    api.step_in({symbol="foo"})
    a.nvim_buf_delete(caller,{unload=true})
    api.open({file="caller"})
    start({name="reloaded"})
    api.step_in({symbol="foo",line=3})
    recent=api.step_out({})
    original=api.step_out({})
  ]])
  eq(child.lua_get("{recent.line,original.line,original.col}"), { 3, 2, 12 })
end

local changed_caller = [[
  start()
  api.step_in({symbol="foo"})
  vim.fn.writefile({"rewritten on disk"}, "caller")
  api.step_out({})
]]

T["step_out preserves unsaved edits when the caller changed on disk"] = function()
  child.lua([[a.nvim_buf_set_lines(caller,0,1,false,{"unsaved"})]])
  child.lua(changed_caller)
  eq(child.lua_get("a.nvim_buf_get_lines(0,0,1,true)"), { "unsaved" })
  eq(child.lua_get("vim.bo.modified"), true)
  eq(child.lua_get('#a.nvim_get_autocmds({event="FileChangedShell"})'), 0)
end

T["step_out keeps the loaded caller with noautoread"] = function()
  child.lua([[vim.o.autoread=false]])
  child.lua(changed_caller)
  eq(child.lua_get("a.nvim_get_current_line()"), "日本😀 foo()")
  eq(child.lua_get("history()"), { false, 0 })
  eq(child.lua_get('#a.nvim_get_autocmds({event="FileChangedShell"})'), 0)
end

local function failed_step(setup)
  child.lua([[
    start()
    api.focus({ranges={{start=2,symbol="foo"}}})
    a.nvim_win_set_cursor(0,{1,2})
    function screen()
      local snap=snapshot()
      snap.jumps=nil
      snap.state.focus_attached=nil
      if snap.state.current then snap.state.current.saved=nil end
      for _,mark in ipairs(snap.marks) do mark[1]=0 end
      return snap
    end
    before=screen()
  ]])
  child.lua(setup)
  child.lua([[res=step()]])
  eq(child.lua_get("res.error.code"), "INTERNAL")
  eq(child.lua_get("screen()"), child.lua_get("before"))
  eq(
    child.lua_get(
      "a.nvim_buf_get_extmarks(caller,a.nvim_get_namespaces().explore_with_ai_stack,0,-1,{})"
    ),
    {}
  )
end

T["step_in restores the caller when BufEnter redirects the jump"] = function()
  failed_step([[
    a.nvim_create_autocmd("BufEnter", {pattern="target.lua",once=true,callback=function()
      vim.cmd("enew")
    end})
  ]])
end

T["step_in restores an unmodified caller that hiding would wipe"] = function()
  failed_step([[
    vim.bo.bufhidden="wipe"
    a.nvim_create_autocmd("BufEnter", {pattern="target.lua",once=true,callback=function()
      vim.cmd("enew")
    end})
  ]])
  eq(child.lua_get("{a.nvim_get_current_buf()==caller,vim.bo.bufhidden}"), { true, "wipe" })
end

T["a caller with bufhidden=wipe goes away once step_in succeeded"] = function()
  child.lua([[start(); vim.bo.bufhidden="wipe"; res=step()]])
  eq(child.lua_get("{res.ok,a.nvim_buf_is_valid(caller)}"), { true, false })
  eq(child.lua_get([[rpc.dispatch("step_out",{}).result.line]]), 2)
end

T["a failed step_in returns to an unsaved caller that changed on disk"] = function()
  child.lua([[
    start()
    a.nvim_buf_set_lines(0,0,1,true,{"-- mine"})
    a.nvim_create_autocmd("BufEnter", {pattern="target.lua",once=true,callback=function()
      vim.fn.writefile({"-- theirs","x","y","z"},"caller")
      vim.uv.fs_utime("caller",1,1)
      vim.cmd("enew")
    end})
    res=step()
  ]])
  eq(child.is_blocked(), false)
  eq(child.lua_get("res.error.code"), "INTERNAL")
  eq(child.lua_get("a.nvim_get_current_buf()==caller"), true)
  eq(child.lua_get("a.nvim_buf_get_lines(0,0,1,true)"), { "-- mine" })
end

T["the time left for the call limits the wait for the server"] = function()
  child.lua([[
    start({silent=true})
    local now=vim.uv.hrtime()
    res=rpc.dispatch("step_in",{symbol="foo"},1100)
    elapsed=(vim.uv.hrtime()-now)/1e6
  ]])
  eq(child.lua_get("res.error.code"), "LSP_TIMEOUT")
  eq(child.lua_get("elapsed < 1000"), true)
end

T["step_in does not move the screen after the caller gave up"] = function()
  child.lua([[start(); before=snapshot(); res=rpc.dispatch("step_in",{symbol="foo"},0)]])
  eq(child.lua_get("res.error.code"), "LSP_TIMEOUT")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["a server that stops during the lookup is not a timeout"] = function()
  child.lua([[
    require("explore_with_ai").setup({lsp_timeout_ms=300})
    local id=start({silent=true})
    vim.defer_fn(function() vim.lsp.get_client_by_id(id):stop(true) end,50)
    res=step()
  ]])
  eq(child.lua_get("res.error.code"), "INTERNAL")
end

T["step_in restores the view and focus if reading the definition fails"] = function()
  failed_step([[
    api.read_range=function()
      pushed=#state.stack
      error("excerpt failed",0)
    end
  ]])
  eq(child.lua_get("pushed"), 1)
  eq(child.lua_get("res.error.message"), "excerpt failed")
end

T["a rollback error does not mask the step_in failure"] = function()
  child.lua([[
    start()
    api.read_range=function()
      require("explore_with_ai.core.focus").clear=function() error("cleanup failed") end
      error("excerpt failed",0)
    end
    res=step()
  ]])
  eq(child.lua_get("res.error.message"), "excerpt failed")
  eq(child.lua_get("#state.stack"), 0)
end

T["a changed caller asks the AI to repeat the lookup"] = function()
  child.lua([[
    local nav=require("explore_with_ai.core.nav")
    nav.definition=function()
      a.nvim_buf_set_lines(caller,0,1,false,{"changed"})
      return {{path=dir.."/target.lua",line=2,col=9}}
    end
    res=step()
  ]])
  eq(child.lua_get("res.error.code"), "INTERNAL")
  eq(child.lua_get([[res.error.message:find("Call nvim_step_in again",1,true) ~= nil]]), true)
end

T["the effective LSP timeout leaves room for the RPC to finish"] = function()
  child.lua([[
    require("explore_with_ai").config.lsp_timeout_ms=12000
    require("explore_with_ai.core.nav").definition=function(_,_,_,timeout)
      effective=timeout
      return {}
    end
    step()
  ]])
  eq(child.lua_get("effective"), 8000)
end

T["references never read files outside the first hundred locations"] = function()
  child.lua([[
    start()
    answer={loc("target.lua",2),loc("many",1)}
    for i=100,1,-1 do table.insert(answer,loc("many",i)) end
    local nav=require("explore_with_ai.core.nav")
    reads={}
    nav.file_lines=function(path)
      table.insert(reads,path)
      return {}
    end
    res=api.references({symbol="foo"})
  ]])
  eq(child.lua_get("reads"), { child.lua_get('dir.."/many"') })
  eq(child.lua_get("{res.total,res.references[100].line}"), { 101, 100 })
end

T["references sort by the displayed path before cutting the list"] = function()
  child.lua([[
    start()
    local outside=loc("outside",1)
    outside.uri=vim.uri_from_fname(dir.."z-outside")
    answer={outside}
    for i=1,100 do table.insert(answer,loc("many",i)) end
    res=api.references({symbol="foo"})
  ]])
  eq(child.lua_get("res.references[1].file"), child.lua_get('dir.."z-outside"'))
end

T["vertical movement after step_out uses the display column of the call"] = function()
  child.lua([[
    vim.bo.tabstop=8
    a.nvim_buf_set_lines(caller,1,3,false,{"\tfoo()","0123456789"})
    start()
    api.step_in({symbol="foo",line=2})
    api.step_out({})
    vim.cmd("normal! j")
  ]])
  eq(child.lua_get("a.nvim_win_get_cursor(0)"), { 3, 8 })
end

return T

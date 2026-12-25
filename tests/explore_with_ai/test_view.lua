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
        vim.fn.writefile({"function root()", "  foo(foo())", "  bar()", "end"}, "caller.lua")
        vim.fn.writefile({"function foo()", "  foo()", "  bar()", "end"}, "target.lua")
        vim.fn.writefile({"function bar() return 1 end"}, "other.lua")
        caller=vim.fn.bufadd(dir.."/caller.lua")
        vim.cmd("hide buffer "..caller)
        vim.bo.buflisted=true
        a.nvim_win_set_cursor(0,{2,2})
        function loc(file, line, col)
          local pos = {line=line-1,character=col or 0}
          return {uri=vim.uri_from_fname(dir.."/"..file),range={start=pos,["end"]=pos}}
        end
        answer = loc("target.lua",1,9)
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
                    if not opts.silent then
                      send(opts.err, type(answer) == "function" and answer(params) or answer)
                    end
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
        client=start()
        a.nvim_create_autocmd("FileType",{pattern="lua",callback=function(args)
          assert(vim.lsp.buf_attach_client(args.buf,client))
        end})
        function expand(opts)
          return api.expand(opts or {symbol="foo",line=2})
        end
        function snapshot()
          return {state=vim.deepcopy(state),buf=a.nvim_get_current_buf(),view=vim.fn.winsaveview(),
            lines=a.nvim_buf_get_lines(0,0,-1,true),column=vim.wo.statuscolumn}
        end
        function history(buf)
          return a.nvim_buf_call(buf,function() return {vim.bo.modified,vim.fn.undotree().seq_last} end)
        end
        function key(lhs)
          a.nvim_feedkeys(vim.keycode(lhs),"mx",false)
        end
        vim.notify=function(msg,level) notice={msg,level} end
      ]])
    end,
    post_once = child.stop,
  },
})

T["expand returns source coordinates and just the body"] = function()
  eq(child.lua_get('rpc.dispatch("expand",{symbol="foo"}).result'), {
    id = 1,
    depth = 1,
    symbol = "foo",
    file = "target.lua",
    line = 1,
    start = 2,
    ["end"] = 3,
    total = 4,
    lines = { "  foo()", "  bar()" },
  })
end

T["view is a read-only scratch buffer without a language server"] = function()
  child.lua("expand()")
  eq(
    child.lua_get(
      "{vim.bo.buftype,vim.bo.bufhidden,vim.bo.modifiable,vim.bo.filetype,#vim.lsp.get_clients({bufnr=0})}"
    ),
    { "nofile", "wipe", false, "lua", 0 }
  )
end

T["view keeps the treesitter highlighting of the source"] = function()
  child.lua([[vim.treesitter.start(); expand()]])
  eq(child.lua_get("vim.treesitter.highlighter.active[state.view.buf] ~= nil"), true)
end

T["view keeps the syntax of a source without treesitter"] = function()
  child.lua([[vim.treesitter.stop(); vim.cmd("syntax on"); vim.bo.syntax="lua"; expand()]])
  eq(child.lua_get("vim.bo[state.view.buf].syntax"), "lua")
end

T["location reports original positions and separate depths"] = function()
  child.lua("expand(); expand()")
  eq(child.lua_get("api.get_location({})"), {
    file = "target.lua",
    line = 2,
    col = 1,
    symbol = "foo",
    word = "foo",
    annotations = 0,
    depth = 0,
    view = { id = 2, depth = 2, expansions = 2 },
  })
end

T["same line numbers resolve in the deepest file"] = function()
  child.lua("expand(); expand()")
  eq(child.lua_get("last.params.textDocument.uri==vim.uri_from_fname(dir..'/target.lua')"), true)
end

T["recursion, subtree collapse and expansion elsewhere"] = function()
  child.lua("expand(); expand(); expand()")
  eq(child.lua_get('rpc.dispatch("collapse",{id=2}).result'), { closed = { 2, 3 }, expansions = 1 })
  eq(child.lua_get("a.nvim_win_get_cursor(0)"), { 3, 2 })
  child.lua([[answer=loc("other.lua",1,9); expand({symbol="bar",id=0})]])
  eq(
    child.lua_get("api.view_rows({}).rows[6]"),
    { id = 4, line = 1, text = "function bar() return 1 end" }
  )
end

T["repeating a call returns its original body without descendants"] = function()
  child.lua("first=expand(); expand(); again=expand({symbol='foo',id=0})")
  eq(child.lua_get("vim.deep_equal(first,again) and state.view.next_id"), 3)
end

T["collapse leaves the root open"] = function()
  child.lua("expand(); api.collapse({id=1})")
  eq(child.lua_get("api.get_location({}).view"), { id = 0, depth = 0, expansions = 0 })
end

T["close restores the window and status column"] = function()
  child.lua([[
    vim.wo[0][0].statuscolumn="old"
    vim.fn.winrestview({topline=2})
    before=vim.fn.winsaveview()
    expand()
    closed=rpc.dispatch("close_view",{})
  ]])
  eq(
    child.lua_get(
      "{closed.ok,a.nvim_get_current_buf()==caller,vim.deep_equal(before,vim.fn.winsaveview()),vim.wo.statuscolumn}"
    ),
    { true, true, true, "old" }
  )
end

T["an unloaded origin is reopened"] = function()
  child.lua("expand(); a.nvim_buf_delete(caller,{unload=true})")
  eq(child.lua_get("api.close_view().file"), "caller.lua")
end

T["bnext forgets the view without setup"] = function()
  child.lua("expand(); vim.cmd.bnext()")
  eq(child.lua_get("state.view==nil"), true)
end

T["source buffers retain their undo histories"] = function()
  child.lua([[
    before=history(caller)
    expand()
    target=state.view.rows[3].buf
    initial=history(target)
    expand()
    api.collapse({id=1})
    api.close_view()
  ]])
  eq(
    child.lua_get("{history(caller),history(target),initial,before}"),
    { { false, 0 }, { false, 0 }, { false, 0 }, { false, 0 } }
  )
end

T["focus limits the initial search"] = function()
  child.lua("api.focus({ranges={{start=3}}})")
  eq(child.lua_get([[rpc.dispatch("expand",{symbol="foo"}).error.code]]), "SYMBOL_NOT_FOUND")
end

T["focus and stack survive a round trip"] = function()
  child.lua(
    "api.focus({ranges={{start=2}}}); focus=state.current; expand({symbol='foo'}); api.close_view()"
  )
  eq(child.lua_get("{focus==state.current,#state.stack}"), { true, 0 })
end

for _, name in ipairs({
  "open",
  "step_in",
  "step_out",
  "focus",
  "annotate",
  "references",
  "read_range",
}) do
  T[name .. " is blocked without changing the view"] = function()
    child.lua("expand(); before=snapshot()")
    eq(child.lua_get('rpc.dispatch("' .. name .. '",{}).error.code'), "VIEW_OPEN")
    eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
  end
end

T["explicit source reads remain available"] = function()
  child.lua("expand()")
  eq(
    child.lua_get([[api.read_range({file="caller.lua",start=2,["end"]=2}).lines]]),
    { "  foo(foo())" }
  )
end

for _, name in ipairs({ "close_view", "view_rows", "collapse", "expand" }) do
  T[name .. " needs a view for a non-root ID"] = function()
    eq(child.lua_get('rpc.dispatch("' .. name .. '",{symbol="foo",id=1}).error.code'), "NO_VIEW")
  end
end

T["changed source text rejects even an already expanded call"] = function()
  child.lua([[expand(); a.nvim_buf_set_lines(caller,1,2,true,{"  changed()"}); before=snapshot()]])
  eq(child.lua_get([[rpc.dispatch("expand",{symbol="foo",id=0}).error.code]]), "VIEW_STALE")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

for code, setup in pairs({
  NOT_EXPANDABLE = [[vim.fn.writefile({"local foo = 1"},"target.lua")]],
  NO_DEFINITION = "answer={}",
  AMBIGUOUS = [[answer={answer,loc("other.lua",1,9)}]],
}) do
  T[code .. " leaves the origin untouched"] = function()
    child.lua(setup .. "; before=snapshot()")
    eq(child.lua_get([[rpc.dispatch("expand",{symbol="foo"}).error.code]]), code)
    eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
  end
end

T["view rows and body results paginate independently"] = function()
  child.lua([[
    local lines={"function foo()"}
    for i=1,501 do table.insert(lines,"  foo()") end
    table.insert(lines,"end")
    vim.fn.writefile(lines,"target.lua")
    require("explore_with_ai").config.view.fold_lines=0
    result=expand()
    page=api.view_rows({})
  ]])
  eq(
    child.lua_get(
      "{#result.lines,result.next,#page.rows,page.next,page.total,#api.view_rows({start=501}).rows}"
    ),
    { 500, 502, 500, 501, 505, 5 }
  )
end

for _, lhs in ipairs({ "ze", "<CR>" }) do
  T[lhs .. " expands the exact occurrence under the cursor"] = function()
    child.lua("expand(); a.nvim_win_set_cursor(0,{2,7}); key('" .. lhs .. "')")
    eq(child.lua_get("state.view.expansions[2].call.col"), 6)
  end
end

T["zc closes only the innermost expansion"] = function()
  child.lua("expand(); expand(); key('zc')")
  eq(child.lua_get("api.get_location({}).view"), { id = 1, depth = 1, expansions = 1 })
end

T["gs reports the source position"] = function()
  child.lua("expand(); key('gs')")
  eq(child.lua_get("notice[1]"), "target.lua:2 (depth 1)")
end

T["q returns to the original buffer and mappings"] = function()
  child.lua("before=vim.fn.maparg('ze','n'); expand(); key('q')")
  eq(
    child.lua_get(
      "{state.view==nil,a.nvim_get_current_buf()==caller,vim.fn.maparg('ze','n')==before}"
    ),
    { true, true, true }
  )
end

T["gd opens the definition using the original source column"] = function()
  child.lua("expand(); a.nvim_win_set_cursor(0,{3,3}); key('gd')")
  eq(
    child.lua_get(
      "{state.view==nil,api.get_location({}).file,last.params.position.character,a.nvim_win_get_cursor(0)}"
    ),
    { true, "target.lua", 3, { 1, 9 } }
  )
end

T["ambiguous gd notifies and keeps the view"] = function()
  child.lua([[expand(); answer={answer,loc("other.lua",1,9)}; key("gd")]])
  eq(child.lua_get("{state.view~=nil,notice[2]==vim.log.levels.ERROR}"), { true, true })
end

T["the status column evaluates to the original line"] = function()
  child.lua("expand()")
  eq(child.lua_get("a.nvim_eval_statusline(vim.wo.statuscolumn,{use_statuscol_lnum=3}).str"), "2 ")
end

T["a mapped argument appears only in the header"] = function()
  child.lua([[
    vim.fn.writefile({"function foo(value)", "  return value", "end"}, "target.lua")
    result = expand()
    page = api.view_rows({})
    ns = a.nvim_create_namespace("explore_with_ai_view")
    marks = a.nvim_buf_get_extmarks(0, ns, 0, -1, {details=true})
  ]])
  eq(
    child.lua_get("marks[1][4].virt_lines[1][1][1]"),
    "  ┌─ [1] foo(value = foo())  target.lua:1"
  )
  eq(child.lua_get("result.args == nil and page.expansions[1].args == nil"), true)
  eq(child.lua_get("page.rows[3]"), { id = 1, line = 2, text = "  return value" })
  eq(
    child.lua_get("{history(caller), history(state.view.rows[3].buf)}"),
    { { false, 0 }, { false, 0 } }
  )
end

T["a zero-argument call shows empty parentheses"] = function()
  child.lua([[expand({symbol="foo", line=2, occurrence=2})]])
  eq(child.lua_get("state.view.rows[3].header"), "┌─ [1] foo()  target.lua:1")
end

T["an arity mismatch keeps a plain header on the first row only"] = function()
  child.lua([[
    expand()
    ns=a.nvim_create_namespace("explore_with_ai_view")
    marks=a.nvim_buf_get_extmarks(0,ns,0,-1,{details=true})
  ]])
  eq(
    child.lua_get("{#marks,marks[1][4].virt_lines[1][1][1],marks[2][4].virt_lines==nil}"),
    { 2, "  ┌─ [1] foo  target.lua:1", true }
  )
end

T["nested calls have inline guides and a depth background"] = function()
  child.lua([[
    expand(); expand()
    ns=a.nvim_create_namespace("explore_with_ai_view")
    mark=a.nvim_buf_get_extmarks(0,ns,{3,0},{3,-1},{details=true})[1][4]
  ]])
  eq(
    child.lua_get("{mark.virt_text_pos,mark.virt_text[1][1],mark.line_hl_group}"),
    { "inline", "    ││", "ExploreWithAiExp2" }
  )
end

T["a failed close keeps the view when the origin is missing"] = function()
  child.lua([[
    expand()
    a.nvim_buf_delete(caller,{unload=true})
    vim.fn.delete("caller.lua")
    before=snapshot()
  ]])
  eq(child.lua_get("rpc.dispatch('close_view',{}).error.code"), "FILE_NOT_FOUND")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["a BufEnter error after the switch still leaves a usable view"] = function()
  child.lua([[
    a.nvim_create_autocmd("BufEnter",{once=true,callback=function() error("boom") end})
    expand()
  ]])
  eq(child.lua_get("a.nvim_get_current_buf()==state.view.buf"), true)
end

T["a redirected BufEnter rolls back the view creation"] = function()
  child.lua([[
    other=a.nvim_create_buf(true,true)
    -- Loading the definition fires BufEnter too, so wait for the view itself.
    a.nvim_create_autocmd("BufEnter",{callback=function()
      if vim.bo.buftype=="nofile" then
        vim.cmd("hide buffer "..other)
        return true
      end
    end})
    before=snapshot()
    res=rpc.dispatch("expand",{symbol="foo"})
  ]])
  eq(child.lua_get("{res.ok,vim.deep_equal(before,snapshot())}"), { false, true })
end

T["a pinned window refuses to open or close the view"] = function()
  child.lua([[vim.wo.winfixbuf=true; before=snapshot(); res=rpc.dispatch("expand",{symbol="foo"})]])
  eq(child.lua_get("res.error.code"), "WINDOW_FIXED")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
  child.lua([[vim.wo.winfixbuf=false; expand(); vim.wo.winfixbuf=true]])
  eq(child.lua_get("rpc.dispatch('close_view',{}).error.code"), "WINDOW_FIXED")
  eq(child.lua_get("a.nvim_get_current_buf()==state.view.buf"), true)
end

T["expand does not change the screen after the caller gave up"] = function()
  child.lua([[before=snapshot(); res=rpc.dispatch("expand",{symbol="foo"},0)]])
  eq(child.lua_get("res.error.code"), "LSP_TIMEOUT")
  eq(child.lua_get("vim.deep_equal(before,snapshot())"), true)
end

T["view operations stay in the pinned window"] = function()
  child.lua([[
    api.get_location({})
    vim.cmd("new")
    other=a.nvim_get_current_win()
    expand()
  ]])
  eq(
    child.lua_get("{a.nvim_get_current_win()==other,a.nvim_win_get_buf(state.win)==state.view.buf}"),
    { true, true }
  )
end

for name, params in pairs({
  collapse = "{id=99}",
  view_rows = "{start=0}",
  expand = "{symbol='foo',id=99}",
}) do
  T[name .. " rejects invalid arguments without changing the view"] = function()
    child.lua("expand(); before=snapshot(); res=rpc.dispatch('" .. name .. "'," .. params .. ")")
    eq(
      child.lua_get("{res.error.code,vim.deep_equal(before,snapshot())}"),
      { "INVALID_ARGS", true }
    )
  end
end

for label, case in pairs({
  ["non-boolean recursive"] = { "{symbol='foo',recursive='yes'}", "recursive" },
  ["unknown scope"] = { "{symbol='foo',scope='buffer'}", "scope" },
  ["zero max_depth"] = { "{symbol='foo',max_depth=0}", "max_depth" },
  ["fractional max_depth"] = { "{symbol='foo',max_depth=1.5}", "max_depth" },
}) do
  T["expand rejects " .. label .. " before touching the screen"] = function()
    child.lua("before=snapshot(); res=rpc.dispatch('expand'," .. case[1] .. ")")
    eq(
      child.lua_get("{res.error.code,res.error.data.arg,vim.deep_equal(before,snapshot())}"),
      { "INVALID_ARGS", case[2], true }
    )
  end
end

local function setup_call_graph()
  child.lua([[
    function word_at(params)
      local path = vim.uri_to_fname(params.textDocument.uri)
      local buf = vim.fn.bufadd(path)
      vim.fn.bufload(buf)
      local text = a.nvim_buf_get_lines(buf, params.position.line, params.position.line + 1, false)[1] or ""
      return text:sub(params.position.character + 1):match("^[%a_][%w_]*")
    end
    defs = {}
    answer = function(params)
      return defs[word_at(params)] or {}
    end
  ]])
end

T["a recursive header maps arguments from the parent body"] = function()
  setup_call_graph()
  child.lua([[
    vim.fn.writefile({"function foo(value)", "  bar(value + 1)", "end"}, "target.lua")
    vim.fn.writefile({"function bar(n) return n end"}, "other.lua")
    defs.foo = loc("target.lua", 1, 9)
    defs.bar = loc("other.lua", 1, 9)
    expand({symbol="foo", line=2, recursive=true})
    ns = a.nvim_create_namespace("explore_with_ai_view")
    marks = a.nvim_buf_get_extmarks(0, ns, 0, -1, {details=true})
  ]])
  eq(
    child.lua_get("marks[2][4].virt_lines[1][1][1]"),
    "    ┌─ [2] bar(n = value + 1)  other.lua:1"
  )
  eq(
    child.lua_get(
      "{history(caller), history(state.view.rows[3].buf), history(state.view.rows[4].buf)}"
    ),
    { { false, 0 }, { false, 0 }, { false, 0 } }
  )
end

T["recursive expansion skips direct recursion and expands other project calls"] = function()
  setup_call_graph()
  child.lua([[
    defs.foo = loc("target.lua", 1, 9)
    defs.bar = loc("other.lua", 1, 9)
    res = rpc.dispatch("expand", { symbol = "foo", line = 2, recursive = true })
    page = api.view_rows({})
  ]])
  eq(child.lua_get("res.ok"), true)
  eq(child.lua_get("page.expansions"), {
    { id = 1, parent = 0, depth = 1, symbol = "foo", file = "target.lua", line = 1 },
    { id = 2, parent = 1, depth = 2, symbol = "bar", file = "other.lua", line = 1 },
  })
  eq(child.lua_get("history(caller)"), { false, 0 })
end

T["recursive expansion stops on indirect recursion"] = function()
  setup_call_graph()
  child.lua([[
    vim.fn.writefile({ "function root()", "  alpha()", "end" }, "caller.lua")
    vim.cmd("edit!")
    vim.fn.writefile({ "function alpha()", "  beta()", "end" }, "alpha.lua")
    vim.fn.writefile({ "function beta()", "  alpha()", "end" }, "beta.lua")
    defs.alpha = loc("alpha.lua", 1, 9)
    defs.beta = loc("beta.lua", 1, 9)
    api.expand({ symbol = "alpha", recursive = true, max_depth = 5 })
  ]])
  eq(child.lua_get("api.view_rows({}).expansions"), {
    { id = 1, parent = 0, depth = 1, symbol = "alpha", file = "alpha.lua", line = 1 },
    { id = 2, parent = 1, depth = 2, symbol = "beta", file = "beta.lua", line = 1 },
  })
end

T["recursive expansion respects max_depth"] = function()
  setup_call_graph()
  child.lua([[
    vim.fn.writefile({ "function root()", "  d1()", "end" }, "caller.lua")
    vim.cmd("edit!")
    vim.fn.writefile({ "function d1()", "  d2()", "end" }, "d1.lua")
    vim.fn.writefile({ "function d2()", "  d3()", "end" }, "d2.lua")
    vim.fn.writefile({ "function d3()", "  d4()", "end" }, "d3.lua")
    vim.fn.writefile({ "function d4() return 1 end" }, "d4.lua")
    defs.d1 = loc("d1.lua", 1, 9)
    defs.d2 = loc("d2.lua", 1, 9)
    defs.d3 = loc("d3.lua", 1, 9)
    defs.d4 = loc("d4.lua", 1, 9)
    api.expand({ symbol = "d1", recursive = true })
    default_count = #api.view_rows({}).expansions
    api.close_view()
    api.expand({ symbol = "d1", recursive = true, max_depth = 2 })
    capped_count = #api.view_rows({}).expansions
  ]])
  eq(child.lua_get("{default_count, capped_count}"), { 3, 2 })
end

T["project scope skips external and excluded directories while scope=all includes them"] = function()
  setup_call_graph()
  child.lua([[
    ext_dir = vim.fn.resolve(vim.fn.tempname())
    vim.fn.mkdir(ext_dir, "p")
    vim.fn.mkdir(dir .. "/vendor", "p")
    vim.fn.mkdir(dir .. "/third_party", "p")
    vim.fn.writefile({ "function root()", "  entry()", "end" }, "caller.lua")
    vim.cmd("edit!")
    vim.fn.writefile({
      "function entry()",
      "  inside()",
      "  vendored()",
      "  third()",
      "  external()",
      "end",
    }, "entry.lua")
    vim.fn.writefile({ "function inside() return 1 end" }, "inside.lua")
    vim.fn.writefile({ "function vendored() return 2 end" }, "vendor/vend.lua")
    vim.fn.writefile({ "function third() return 3 end" }, "third_party/tp.lua")
    vim.fn.writefile({ "function external() return 4 end" }, ext_dir .. "/ext.lua")
    local pos = { line = 0, character = 9 }
    defs.entry = loc("entry.lua", 1, 9)
    defs.inside = loc("inside.lua", 1, 9)
    defs.vendored = loc("vendor/vend.lua", 1, 9)
    defs.third = loc("third_party/tp.lua", 1, 9)
    defs.external = { uri = vim.uri_from_fname(ext_dir .. "/ext.lua"), range = { start = pos, ["end"] = pos } }

    api.expand({ symbol = "entry", recursive = true })
    proj_symbols = vim.tbl_map(function(e) return e.symbol end, api.view_rows({}).expansions)
    api.close_view()

    api.expand({ symbol = "entry", recursive = true, scope = "all" })
    all_symbols = vim.tbl_map(function(e) return e.symbol end, api.view_rows({}).expansions)
    api.close_view()

    require("explore_with_ai").setup({ view = { exclude_dirs = { "third_party" } } })
    api.expand({ symbol = "entry", recursive = true })
    custom_symbols = vim.tbl_map(function(e) return e.symbol end, api.view_rows({}).expansions)
  ]])
  eq(child.lua_get("proj_symbols"), { "entry", "inside", "third" })
  eq(child.lua_get("all_symbols"), { "entry", "inside", "vendored", "third", "external" })
  eq(child.lua_get("custom_symbols"), { "entry", "inside", "vendored" })
end

T["recursive expansion skips non-fatal child lookup failures"] = function()
  setup_call_graph()
  child.lua([[
    vim.fn.writefile({ "function root()", "  entry()", "end" }, "caller.lua")
    vim.cmd("edit!")
    vim.fn.writefile({
      "function entry()",
      "  missing()",
      "  ambig()",
      "  not_fn()",
      "  good()",
      "end",
    }, "entry.lua")
    vim.fn.writefile({ "local not_fn = 1" }, "not_fn.lua")
    vim.fn.writefile({ "function good() return 1 end" }, "good.lua")
    defs.entry = loc("entry.lua", 1, 9)
    defs.missing = {}
    defs.ambig = { loc("target.lua", 1, 9), loc("other.lua", 1, 9) }
    defs.not_fn = loc("not_fn.lua", 1, 6)
    defs.good = loc("good.lua", 1, 9)
    api.expand({ symbol = "entry", recursive = true })
  ]])
  eq(
    child.lua_get("vim.tbl_map(function(e) return e.symbol end, api.view_rows({}).expansions)"),
    { "entry", "good" }
  )
end

T["zE is mapped locally in the view buffer and expands recursively"] = function()
  setup_call_graph()
  child.lua([[
    defs.foo = loc("target.lua", 1, 9)
    defs.bar = loc("other.lua", 1, 9)
    -- Open the view first with single expand on bar(), then press zE on foo()
    api.expand({ symbol = "bar", line = 3 })
    has_map = vim.fn.maparg("zE", "n", false, true).buffer == 1
    a.nvim_win_set_cursor(0, { 2, 2 })
    key("zE")
    expansions = api.view_rows({}).expansions
    key("q")
    after_close = vim.fn.maparg("zE", "n")
  ]])
  eq(child.lua_get("{has_map, #expansions, after_close}"), { true, 3, "" })
end

T["recursive expand on an already-expanded call expands its remaining children without duplicating"] = function()
  setup_call_graph()
  child.lua([[
    defs.foo = loc("target.lua", 1, 9)
    defs.bar = loc("other.lua", 1, 9)
    first = api.expand({ symbol = "foo", line = 2, id = 0 })
    second = api.expand({ symbol = "foo", line = 2, id = 0, recursive = true })
    again = api.expand({ symbol = "foo", line = 2, id = 0, recursive = true })
  ]])
  eq(
    child.lua_get("{first.id, second.id, again.id, #api.view_rows({}).expansions}"),
    { 1, 1, 1, 2 }
  )
end

T["view.calls extracts treesitter and fallback call sites"] = function()
  child.lua([[
    vmod = require("explore_with_ai.core.view")
    b = a.nvim_create_buf(false, true)
    vim.bo[b].filetype = "lua"
    a.nvim_buf_set_lines(b, 0, -1, true, {
      "function demo()",
      "  pkg.alpha(obj:beta())",
      "end",
    })
    ts_calls = vmod.calls(b, 2, 2)

    b2 = a.nvim_create_buf(false, true)
    vim.bo[b2].filetype = "no_such_parser"
    a.nvim_buf_set_lines(b2, 0, -1, true, {
      "function skip_decl()",
      "  if (cond) then one(two()) end",
    })
    fb_calls = vmod.calls(b2, 1, 2)
  ]])
  eq(child.lua_get("ts_calls"), {
    { lnum = 2, col = 6, symbol = "alpha" },
    { lnum = 2, col = 16, symbol = "beta" },
  })
  eq(child.lua_get("fb_calls"), {
    { lnum = 2, col = 17, symbol = "one" },
    { lnum = 2, col = 21, symbol = "two" },
  })
end

T["split layout opens a side-by-side window and preserves the original window"] = function()
  child.lua([[
    origin_win=a.nvim_get_current_win()
    vim.wo[0][0].statuscolumn="old"
    vim.fn.winrestview({topline=2})
    before_view=vim.fn.winsaveview()
    expand({symbol="foo",line=2,layout="split"})
  ]])
  eq(
    child.lua_get([[{
      #a.nvim_list_wins(),
      a.nvim_get_current_win()==state.view.win,
      state.win==state.view.win,
      state.view.win~=origin_win,
      state.view.origin.win==origin_win,
      state.view.layout,
      a.nvim_win_get_buf(origin_win)==caller,
      a.nvim_win_get_buf(state.view.win)==state.view.buf,
      vim.wo[origin_win][0].statuscolumn,
      vim.deep_equal(before_view,a.nvim_win_call(origin_win,vim.fn.winsaveview)),
      vim.wo[state.view.win][0].foldenable,
      a.nvim_eval_statusline(vim.wo[state.view.win].statuscolumn,{use_statuscol_lnum=3}).str,
      history(caller),
    }]]),
    { 2, true, true, true, true, "split", true, true, "old", true, false, "2 ", { false, 0 } }
  )
end

T["close_view closes the split window and returns to the original window"] = function()
  child.lua([[
    origin_win=a.nvim_get_current_win()
    expand({symbol="foo",line=2,layout="split"})
    view_buf=state.view.buf
    closed=api.close_view()
  ]])
  eq(
    child.lua_get([[{
      #a.nvim_list_wins(),
      a.nvim_get_current_win()==origin_win,
      state.win==origin_win,
      state.view==nil,
      a.nvim_buf_is_valid(view_buf),
      closed.file,
      history(caller),
    }]]),
    { 1, true, true, true, false, "caller.lua", { false, 0 } }
  )
end

T["q closes the split window and returns to the original window"] = function()
  child.lua([[
    origin_win=a.nvim_get_current_win()
    expand({symbol="foo",line=2,layout="split"})
    view_buf=state.view.buf
    key("q")
  ]])
  eq(
    child.lua_get([[{
      #a.nvim_list_wins(),
      a.nvim_get_current_win()==origin_win,
      state.win==origin_win,
      state.view==nil,
      a.nvim_buf_is_valid(view_buf),
      a.nvim_get_current_buf()==caller,
      history(caller),
    }]]),
    { 1, true, true, true, false, true, { false, 0 } }
  )
end

T["gd in a split view closes the split and opens the definition in the original window"] = function()
  child.lua([[
    origin_win=a.nvim_get_current_win()
    expand({symbol="foo",line=2,layout="split"})
    a.nvim_win_set_cursor(0,{3,3})
    key("gd")
  ]])
  eq(
    child.lua_get([[{
      #a.nvim_list_wins(),
      a.nvim_get_current_win()==origin_win,
      state.win==origin_win,
      state.view==nil,
      api.get_location({}).file,
      a.nvim_win_get_cursor(0),
      history(caller),
    }]]),
    { 1, true, true, true, "target.lua", { 1, 9 }, { false, 0 } }
  )
end

T["closing a split view falls back when the original window was closed"] = function()
  child.lua([[
    origin_win=a.nvim_get_current_win()
    expand({symbol="foo",line=2,layout="split"})
    a.nvim_win_close(origin_win,true)
    closed=api.close_view()
  ]])
  eq(
    child.lua_get(
      "{#a.nvim_list_wins(),a.nvim_get_current_buf()==caller,state.view==nil,closed.file}"
    ),
    { 1, true, true, "caller.lua" }
  )
end

T["subsequent expand keeps the existing view despite a mismatched layout"] = function()
  child.lua([[
    expand({symbol="foo",line=2,layout="split"})
    expand({symbol="foo",line=2,layout="replace"})
  ]])
  eq(
    child.lua_get("{#a.nvim_list_wins(),state.view.layout,api.get_location({}).view.expansions}"),
    { 2, "split", 2 }
  )
end

T["a redirected BufEnter rolls back split view creation"] = function()
  child.lua([[
    other=a.nvim_create_buf(true,true)
    a.nvim_create_autocmd("BufEnter",{callback=function()
      if vim.bo.buftype=="nofile" then
        vim.cmd("hide buffer "..other)
        return true
      end
    end})
    wins_before=a.nvim_list_wins()
    before=snapshot()
    res=rpc.dispatch("expand",{symbol="foo",layout="split"})
  ]])
  eq(
    child.lua_get(
      "{res.ok,vim.deep_equal(wins_before,a.nvim_list_wins()),vim.deep_equal(before,snapshot())}"
    ),
    { false, true, true }
  )
end

T["invalid layout raises INVALID_ARGS with data.arg layout"] = function()
  child.lua([[
    before=snapshot()
    bad=rpc.dispatch("expand",{symbol="foo",layout="overlay"})
    non_str=rpc.dispatch("expand",{symbol="foo",layout=false})
  ]])
  eq(
    child.lua_get([[{
      bad.error.code,
      bad.error.data.arg,
      non_str.error.code,
      non_str.error.data.arg,
      vim.deep_equal(before,snapshot()),
      history(caller),
    }]]),
    { "INVALID_ARGS", "layout", "INVALID_ARGS", "layout", true, { false, 0 } }
  )
end

-- Folding long bodies and partial expansion.

local function fold_lines(n)
  child.lua(([[require("explore_with_ai").config.view.fold_lines=%d]]):format(n))
end

local function view_texts()
  return child.lua_get("vim.tbl_map(function(row) return row.text end,state.view.rows)")
end

T["the default config folds after 30 lines"] = function()
  eq(child.lua_get([[require("explore_with_ai").config.view.fold_lines]]), 30)
end

T["setup changes fold_lines"] = function()
  child.lua([[require("explore_with_ai").setup({view={fold_lines=5}})]])
  eq(child.lua_get([[require("explore_with_ai").config.view]]), {
    exclude_dirs = { "vendor", "node_modules", ".git" },
    fold_lines = 5,
  })
end

T["a long body shows its head and a folded row"] = function()
  fold_lines(1)
  local result = child.lua_get("expand()")
  eq({ result.lines, result.start, result["end"], result.next }, { { "  foo()" }, 2, 2, 3 })
  eq(
    view_texts(),
    { "function root()", "  foo(foo())", "  foo()", "… 1 lines", "  bar()", "end" }
  )
  eq(child.lua_get("api.view_rows({}).rows[4]"), { id = 1, line = 3, text = "… 1 lines" })
end

T["fold_lines 0 disables folding"] = function()
  fold_lines(0)
  child.lua("expand()")
  eq(view_texts(), { "function root()", "  foo(foo())", "  foo()", "  bar()", "  bar()", "end" })
end

for _, lhs in ipairs({ "ze", "<CR>" }) do
  T[lhs .. " on a folded row reveals the rest"] = function()
    fold_lines(1)
    child.lua("expand(); a.nvim_win_set_cursor(0,{4,0}); key(...)", { lhs })
    eq(view_texts(), { "function root()", "  foo(foo())", "  foo()", "  bar()", "  bar()", "end" })
    eq(
      child.lua_get("{state.view.rows[4].lnum,state.view.rows[4].path,a.nvim_win_get_cursor(0)}"),
      {
        3,
        { 1 },
        { 4, 0 },
      }
    )
    eq(child.lua_get("{history(caller),history(state.view.rows[3].buf),notice==nil}"), {
      { false, 0 },
      { false, 0 },
      true,
    })
  end
end

T["calls inside a fold are not found until it is opened"] = function()
  fold_lines(1)
  child.lua("expand()")
  eq(child.lua_get([[rpc.dispatch("expand",{symbol="bar",id=1}).error.code]]), "SYMBOL_NOT_FOUND")
  child.lua([[a.nvim_win_set_cursor(0,{4,0}); key("ze"); answer=loc("other.lua",1,9)]])
  eq(child.lua_get([[rpc.dispatch("expand",{symbol="bar",id=1}).result.lines]]), {
    "function bar() return 1 end",
  })
end

T["lines narrows the body and does not fold"] = function()
  fold_lines(1)
  local result = child.lua_get(
    [[rpc.dispatch("expand",{symbol="foo",line=2,lines={start=3,["end"]=10}}).result]]
  )
  eq({ result.lines, result.start, result["end"], result.next }, { { "  bar()" }, 3, 3, nil })
  eq(view_texts(), { "function root()", "  foo(foo())", "  bar()", "  bar()", "end" })
end

T["lines clamps a range that starts before the body"] = function()
  local result =
    child.lua_get([[rpc.dispatch("expand",{symbol="foo",line=2,lines={start=1,["end"]=2}}).result]])
  eq({ result.lines, result.start, result["end"] }, { { "  foo()" }, 2, 2 })
end

for name, case in pairs({
  ["lines must be a table"] = { [["3-4"]], "lines" },
  ["lines needs an end"] = { "{start=3}", "lines.end" },
  ["lines needs a positive start"] = { '{start=0,["end"]=3}', "lines.start" },
  ["lines end must not precede start"] = { '{start=3,["end"]=2}', "lines.end" },
  ["lines must overlap the body"] = { '{start=4,["end"]=9}', "lines" },
}) do
  T[name] = function()
    child.lua(
      "before=snapshot(); bad=rpc.dispatch('expand',{symbol='foo',line=2,lines=" .. case[1] .. "})"
    )
    eq(
      child.lua_get("{bad.error.code,bad.error.data.arg,vim.deep_equal(before,snapshot())}"),
      { "INVALID_ARGS", case[2], true }
    )
  end
end

T["recursive expansion folds nested bodies"] = function()
  fold_lines(1)
  child.lua([[api.expand({symbol="foo",line=2,recursive=true,scope="all",max_depth=2})]])
  eq(vim.tbl_contains(view_texts(), "… 1 lines"), true)
  eq(child.lua_get("state.view.next_id"), 2)
end

return T

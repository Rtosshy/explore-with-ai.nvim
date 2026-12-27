local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        view = require("explore_with_ai.core.view")
        v = {rows=view.rows(1,10,{"f(f())","g()"}),expansions={},next_id=1}
        function insert(i,col)
          local exp={buf=2,file="f.lua",symbol="f",line=9,start=10}
          v,first=view.insert(v,i,col or 0,exp,{"f()","g()"},2)
        end
        function paths()
          return vim.tbl_map(function(row) return row.path end,v.rows)
        end
        function body(lines,ft,line,col)
          vim.bo.filetype=ft
          vim.api.nvim_buf_set_lines(0,0,-1,true,lines)
          return {require("explore_with_ai.core.nav").function_body(0,line,col)}
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["a body follows its call"] = function()
  child.lua("insert(1)")
  eq(child.lua_get("paths()"), { {}, { 1 }, { 1 }, {} })
end

T["siblings follow the entire earlier subtree"] = function()
  child.lua("insert(1); insert(2); insert(1,2)")
  eq(child.lua_get("paths()"), { {}, { 1 }, { 1, 2 }, { 1, 2 }, { 1 }, { 3 }, { 3 }, {} })
end

T["indentation accumulates across levels"] = function()
  child.lua("insert(1); insert(2)")
  eq(child.lua_get("v.rows[3].pad"), 4)
end

T["duplicate detection distinguishes columns"] = function()
  child.lua("insert(1); insert(1,2)")
  eq(child.lua_get("view.existing(v,1,2).id"), 2)
end

T["collapse removes descendants and returns the calling row"] = function()
  child.lua("insert(1); insert(2); insert(3); v,closed,call=view.collapse(v,2)")
  eq(child.lua_get("{paths(),closed,call}"), { { {}, { 1 }, { 1 }, {} }, { 2, 3 }, 2 })
end

T["a different call after collapse gets a fresh ID"] = function()
  child.lua("insert(1); insert(2); v=view.collapse(v,2); insert(4)")
  eq(child.lua_get("paths()"), { {}, { 1 }, { 1 }, {}, { 3 }, { 3 } })
end

for name, case in pairs({
  ["line selects the deepest copy"] = { "1,10", { 3, 0 } },
  ["an explicit root excludes descendants"] = { "2,10,0", { 1, 2 } },
  ["an explicit parent excludes descendants"] = { "1,10,1", { 2, 0 } },
  ["occurrences span rows without a line"] = { "4", { 3, 0 } },
  ["a missing occurrence never falls back to a shallower row"] = { "2,10", {} },
}) do
  T[name] = function()
    child.lua("insert(1); insert(2); i,col=view.find(v.rows,'f'," .. case[1] .. ")")
    eq(child.lua_get("{i,col}"), case[2])
  end
end

T["equal depths prefer the earlier sibling"] = function()
  child.lua("insert(1); insert(1,2)")
  eq(child.lua_get("view.find(v.rows,'f',1,10)"), 2)
end

T["a partial page still describes all expansions"] = function()
  child.lua("insert(1); insert(2)")
  eq(
    child.lua_get("view.page(v,'root',6).expansions[2]"),
    { id = 2, parent = 1, depth = 2, symbol = "f", file = "f.lua", line = 9 }
  )
end

T["virtual and wrapped lines have no number"] = function()
  eq(
    child.lua_get("vim.tbl_map(function(n) return view.statuscolumn(v.rows[1],n) end,{-1,0,1})"),
    { "", "10 ", "" }
  )
end

T["braces are excluded from a multiline body"] = function()
  eq(child.lua_get([[body({"int f() {","  return 1;","}"},"c",1,4)]]), { 2, 2 })
end

T["one-line functions retain the whole line"] = function()
  eq(child.lua_get([[body({"int f() { return 1; }"},"c",1,4)]]), { 1, 1 })
end

T["a declaration without a body is not expandable"] = function()
  eq(child.lua_get([[body({"int f();"},"c",1,4)]]), {})
end

T["a local variable does not expand its enclosing function"] = function()
  eq(child.lua_get([[body({"function f()","  local x = 1","end"},"lua",2,8)]]), {})
end

T["a missing parser has no body"] = function()
  eq(child.lua_get([[body({"foo"},"unknown",1,0)]]), {})
end

-- Folding long bodies.

local function fold(n)
  child.lua(([[
    exp={buf=2,file="f.lua",symbol="f",line=9,start=10,count=3}
    v,first=view.insert(v,1,0,exp,{"a()","b()","c()"},2,%s)
  ]]):format(n))
end

local function texts()
  return child.lua_get("vim.tbl_map(function(row) return row.text end,v.rows)")
end

T["a body longer than fold_lines keeps its head and one folded row"] = function()
  fold(1)
  eq(texts(), { "f(f())", "a()", "… 2 lines", "g()" })
  eq(
    child.lua_get("v.rows[3].folded"),
    { buf = 2, start = 11, ["end"] = 12, lines = { "b()", "c()" } }
  )
  eq(child.lua_get("{v.rows[3].lnum,v.rows[3].path,v.rows[3].pad}"), { 11, { 1 }, 2 })
end

for name, n in pairs({
  ["a body of exactly fold_lines is not folded"] = "3",
  ["fold_lines 0 disables folding"] = "0",
  ["no fold_lines disables folding"] = "nil",
}) do
  T[name] = function()
    fold(n)
    eq(texts(), { "f(f())", "a()", "b()", "c()", "g()" })
  end
end

T["unfold replaces the folded row with the hidden lines"] = function()
  fold(1)
  child.lua("v,count=view.unfold(v,3)")
  eq(texts(), { "f(f())", "a()", "b()", "c()", "g()" })
  eq(
    child.lua_get("{count,v.rows[4].lnum,v.rows[4].path,v.rows[4].pad,v.rows[4].folded==nil}"),
    { 2, 12, { 1 }, 2, true }
  )
end

T["unfold ignores a row that is not folded"] = function()
  fold(1)
  child.lua("v,count=view.unfold(v,2)")
  eq(child.lua_get("count"), 0)
  eq(texts(), { "f(f())", "a()", "… 2 lines", "g()" })
end

T["folded rows are not searched"] = function()
  fold(1)
  eq(child.lua_get("select(3,view.find(v.rows,'lines',1))"), 0)
  eq(child.lua_get("view.row_index(v,1,11)"), vim.NIL)
end

T["a result lists only the shown lines and points next at the fold"] = function()
  fold(1)
  eq(child.lua_get("view.result(v,exp)"), {
    id = 1,
    depth = 1,
    symbol = "f",
    file = "f.lua",
    line = 9,
    start = 10,
    ["end"] = 10,
    lines = { "a()" },
    next = 11,
  })
end

T["collapse removes the folded row"] = function()
  fold(1)
  child.lua("v=view.collapse(v,1)")
  eq(texts(), { "f(f())", "g()" })
end

T["the folded row is drawn as a comment"] = function()
  fold(1)
  child.lua([[
    v.buf=vim.api.nvim_create_buf(false,true)
    view.draw(v)
    marks=vim.api.nvim_buf_get_extmarks(v.buf,-1,{2,0},{2,0},{details=true})
  ]])
  eq(child.lua_get("marks[1][4].hl_group"), "Comment")
end

T["occurrence counts whole symbols at byte offsets"] = function()
  eq(child.lua_get([[view.occurrence("foo foobar あ foo()", "foo", 16)]]), 2)
end

T["occurrence excludes the end column and gaps"] = function()
  eq(child.lua_get([[view.occurrence("foo foo", "foo", 3) == nil]]), true)
  eq(child.lua_get([[view.occurrence("foo", "bar", 0) == nil]]), true)
end

return T

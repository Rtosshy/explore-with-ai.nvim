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

return T

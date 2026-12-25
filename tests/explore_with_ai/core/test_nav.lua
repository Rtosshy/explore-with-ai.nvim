local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        nav = require("explore_with_ai.core.nav")
        vim.bo.filetype = "lua"
        vim.api.nvim_buf_set_lines(0, 0, -1, false, {
          "local function outer()",
          "  local function inner() return 1 end",
          "  return function() return 2 end",
          "end",
          "local x = function() return 3 end",
        })
      ]])
    end,
    post_once = child.stop,
  },
})

T["parses without highlighting and finds the innermost declaration"] = function()
  eq(child.lua_get("nav.enclosing_function(0, 2, 26)"), "inner")
end

T["skips an anonymous function inside a named one"] = function()
  eq(child.lua_get("nav.enclosing_function(0, 3, 23)"), "outer")
end

T["omits the name for a top-level anonymous function"] = function()
  eq(child.lua_get("nav.enclosing_function(0, 5, 25) == nil"), true)
end

T["does not require a parser"] = function()
  child.lua([[vim.bo.filetype = "no_such_parser"]])
  eq(child.lua_get("nav.enclosing_function(0, 1, 0) == nil"), true)
end

for name, parse in pairs({ ["returns nil"] = "return nil", raises = "error('boom')" }) do
  T["omits the name when parse " .. name] = function()
    child.lua(([[
      vim.treesitter.get_parser = function() return {parse = function() %s end} end
    ]]):format(parse))
    eq(child.lua_get("nav.enclosing_function(0, 2, 26) == nil"), true)
  end
end

T["function_range picks the innermost named function"] = function()
  eq(child.lua_get("{nav.function_range(0,2,26)}"), { 2, 2 })
end

T["function_range skips anonymous functions"] = function()
  eq(child.lua_get("{nav.function_range(0,3,23)}"), { 1, 4 })
end

T["function_range includes the top-level variable declaration"] = function()
  eq(child.lua_get("{nav.function_range(0,5,25)}"), { 5, 5 })
end

T["function_range clips its fallback to the buffer"] = function()
  child.lua([[vim.bo.filetype="no_such_parser"]])
  eq(child.lua_get("{nav.function_range(0,3,0)}"), { 1, 5 })
end

T["function_range includes fifteen lines on either side without a parser"] = function()
  child.lua([[
    vim.bo.filetype="no_such_parser"
    vim.api.nvim_buf_set_lines(0,0,-1,false,vim.fn["repeat"]({"x"},50))
  ]])
  eq(child.lua_get("{nav.function_range(0,20,0)}"), { 5, 35 })
end

T["overlapping ranges count each match only once"] = function()
  child.lua([[
    ranges={{start=1,["end"]=2},{start=2,["end"]=3}}
    lines={"", "f f", "f"}
  ]])
  eq(child.lua_get([[nav.find_symbol(lines,ranges,"f",3)]]), { 3, 0, 1 })
end

T["overlapping ranges report the distinct match count on a miss"] = function()
  child.lua([[_,found=nav.find_symbol({"f"},{{start=1},{start=1}},"f",2)]])
  eq(child.lua_get("found"), 1)
end

local c_function = [[
  vim.bo.filetype="c"
  vim.api.nvim_buf_set_lines(0,0,-1,false,{
    "int x;", "int *lookup(void) {", "  return &x;", "}", "int y;"
  })
]]

T["function_range follows a C pointer declarator"] = function()
  child.lua(c_function)
  eq(child.lua_get("{nav.function_range(0,2,5)}"), { 2, 4 })
end

T["enclosing_function extracts the C name without the signature"] = function()
  child.lua(c_function)
  eq(child.lua_get("nav.enclosing_function(0,3,3)"), "lookup")
end

return T

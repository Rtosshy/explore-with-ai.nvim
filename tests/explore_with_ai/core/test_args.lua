---@diagnostic disable: invisible
local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        args = require("explore_with_ai.core.args")
        nav = require("explore_with_ai.core.nav")
        vim.bo.filetype = "lua"
        function source(...)
          vim.api.nvim_buf_set_lines(0, 0, -1, false, {...})
        end
        w = {name = "w", variadic = false}
        a = {name = "a", variadic = true}
      ]])
    end,
    post_once = child.stop,
  },
})

T["_shorten collapses whitespace"] = function()
  eq(child.lua_get([[args._shorten("  x\n +\t  y ")]]), "x + y")
end

T["_shorten preserves exactly 30 cells"] = function()
  eq(child.lua_get([[args._shorten(("界"):rep(15))]]), ("界"):rep(15))
end

T["_shorten reserves space for the ellipsis"] = function()
  eq(child.lua_get([[args._shorten(("x"):rep(31))]]), ("x"):rep(29) .. "…")
end

T["_shorten does not split wide characters"] = function()
  eq(child.lua_get([[args._shorten(("界"):rep(16))]]), ("界"):rep(14) .. "…")
end

T["_call_args keeps expressions intact and skips comments"] = function()
  child.lua([[source("obj.foo(x, -- comment", "  bar(1, 2))")]])
  eq(child.lua_get("args._call_args(0, 1, 4)"), { "x", "bar(1, 2)" })
end

T["_call_args selects the inner call"] = function()
  child.lua([[source("foo(bar(1), 2)")]])
  eq(child.lua_get("args._call_args(0, 1, 4)"), { "1" })
end

for label, col in pairs({ receiver = 0, separator = 3, interior = 5, argument = 8 }) do
  T["_call_args rejects the " .. label] = function()
    child.lua([[source("obj.foo(x)")]])
    eq(child.lua_get(("args._call_args(0, 1, %d) == nil"):format(col)), true)
  end
end

T["_call_args requires a call"] = function()
  child.lua([[source("local x = foo")]])
  eq(child.lua_get("args._call_args(0, 1, 10) == nil"), true)
end

T["_params reads names and Lua varargs"] = function()
  child.lua([[source("function foo(x, -- comment", "  y, ...) end")]])
  eq(child.lua_get("args._params(0, 1, 9)"), {
    { name = "x", variadic = false },
    { name = "y", variadic = false },
    { name = "...", variadic = true },
  })
end

T["_params does not borrow an outer parameter list"] = function()
  child.lua([[source("function outer(x)", "  local inner = function(y) end", "end")]])
  eq(child.lua_get("args._params(0, 2, 8) == nil"), true)
end

T["_params rejects positions in the parameter list"] = function()
  child.lua([[source("function foo(x) end")]])
  eq(child.lua_get("args._params(0, 1, 13) == nil"), true)
end

-- Stand in for parameter and argument lists from parsers unavailable in tests.
local function fake_list(kind)
  child.lua(
    [[
    local kind = ...
    local item = {
      named = function() return true end,
      type = function() return kind end,
      field = function() return {} end,
    }
    list = {
      has_error = function() return false end,
      iter_children = function() return coroutine.wrap(function() coroutine.yield(item) end) end,
    }
  ]],
    { kind }
  )
end

T["_params rejects an unnamed Go variadic parameter"] = function()
  fake_list("variadic_parameter_declaration")
  child.lua([[
    nav.function_at_name = function()
      return {field = function() return {list} end}
    end
  ]])
  eq(child.lua_get("args._params(0, 1, 0) == nil"), true)
end

T["_call_args rejects keyword arguments"] = function()
  fake_list("keyword_argument")
  child.lua([[
    local callee = {type = function() return "identifier" end, start = function() return 0, 0 end}
    nav.node_at = function()
      return {
        type = function() return "call" end,
        field = function(_, field) return {field == "arguments" and list or callee} end,
      }
    end
  ]])
  eq(child.lua_get("args._call_args(0, 1, 0) == nil"), true)
end

for label, case in pairs({
  ["empty call"] = { "{}", "{}", "()" },
  ["same name"] = { "{w}", "{'w'}", "(w)" },
  ["different name"] = { "{w}", "{'os.Stdout'}", "(w = os.Stdout)" },
  ["forwarded Go slice"] = { "{w,a}", "{'os.Stdout','a...'}", "(w = os.Stdout, a...)" },
  ["several variadic arguments"] = { "{w,a}", "{'w','x','y'}", "(w, a... = x, y)" },
  ["omitted variadic tail"] = { "{w,a}", "{'w'}", "(w)" },
  ["empty variadic call"] = { "{a}", "{}", "()" },
  ["Lua varargs"] = { "{{name='...',variadic=true}}", "{'x','y'}", "(... = x, y)" },
  ["too few arguments"] = { "{w,a}", "{}" },
  ["too many arguments"] = { "{w}", "{'x','y'}" },
  ["non-final variadic"] = { "{a,w}", "{'x','y'}" },
}) do
  T["_format handles " .. label] = function()
    local expr = ("args._format(%s, %s)"):format(case[1], case[2])
    if case[3] then
      eq(child.lua_get(expr), case[3])
    else
      eq(child.lua_get(expr .. " == nil"), true)
    end
  end
end

T["describe maps a Lua method without adding self"] = function()
  child.lua([[source("obj:foo(1, ...)", "function obj:foo(x, ...) end")]])
  eq(child.lua_get("args.describe(0, 1, 4, 0, 2, 13)"), "(x = 1, ...)")
end

for _, syntax in ipairs({ { ":", "." }, { ".", ":" } }) do
  T["describe rejects " .. syntax[1] .. " calls to " .. syntax[2] .. " definitions"] = function()
    child.lua(([[source("obj%sfoo(1)", "function obj%sfoo(x) end")]]):format(syntax[1], syntax[2]))
    eq(child.lua_get("args.describe(0, 1, 4, 0, 2, 13) == nil"), true)
  end
end

T["describe falls back without a parser"] = function()
  child.lua([[vim.bo.filetype = "no_such_parser"]])
  eq(child.lua_get("args.describe(0, 1, 0, 0, 2, 9) == nil"), true)
end

T["describe contains unexpected parser errors"] = function()
  child.lua([[nav.node_at = function() error("failed") end]])
  eq(child.lua_get("args.describe(0, 1, 0, 0, 2, 9) == nil"), true)
end

return T

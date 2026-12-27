---@diagnostic disable: invisible
local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[available = require("explore_with_ai.view_api")._available_name]])
    end,
    post_once = child.stop,
  },
})

T["an unused name needs no suffix"] = function()
  eq(child.lua_get([[available("ewai://fn", {})]]), "ewai://fn")
end

T["the first unused suffix wins"] = function()
  eq(child.lua_get([[available("fn", {fn=true, ["fn#2"]=true, ["fn#4"]=true})]]), "fn#3")
end

return T

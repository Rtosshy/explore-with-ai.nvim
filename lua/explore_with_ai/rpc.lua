--- The only entry point called from outside Neovim (the MCP server):
---
---   require("explore_with_ai.rpc").dispatch(method, params, remaining_ms)
---
--- Every call returns one of
---   { ok = true,  result = ... }
---   { ok = false, error = { code = "...", message = "...", data = ... } }
--- and never raises, so errors never leak as raw RPC errors.
---@class explore_with_ai.rpc
---@field protocol integer Bumped when dispatch or any method changes incompatibly.
local M = {}

M.protocol = 1

---@class explore_with_ai.rpc.Error
---@field code string
---@field message string
---@field data? any

---@class explore_with_ai.rpc.Response
---@field ok boolean
---@field result? any
---@field error? explore_with_ai.rpc.Error

local api = require("explore_with_ai.api")

---@type table<string, fun(params: table, deadline?: number): any>
local methods = {
  get_location = api.get_location,
  read_range = api.read_range,
  expand = api.expand,
  collapse = api.collapse,
  view_rows = api.view_rows,
  close_view = api.close_view,
  open = api.open,
  step_in = api.step_in,
  step_out = api.step_out,
  references = api.references,
  focus = api.focus,
  clear_focus = api.clear_focus,
  annotate = api.annotate,
  update_annotation = api.update_annotation,
  remove_annotation = api.remove_annotation,
  list_annotations = api.list_annotations,
  clear_annotations = api.clear_annotations,
  clear = api.clear,
}

function methods.hello()
  return {
    protocol = M.protocol,
    plugin_version = require("explore_with_ai").version,
    -- tostring keeps the prerelease suffix (e.g. "0.12.0-dev").
    nvim_version = tostring(vim.version()),
  }
end

---@param method string
---@param params? table
---@param remaining_ms? integer
---@return explore_with_ai.rpc.Response
function M.dispatch(method, params, remaining_ms)
  local fn = methods[method]
  if fn == nil then
    return {
      ok = false,
      error = {
        code = "INVALID_ARGS",
        message = "unknown method: " .. tostring(method),
        data = { arg = "method" },
      },
    }
  end

  -- A msgpack nil arrives as vim.NIL, not nil.
  if params == nil or params == vim.NIL then
    params = {}
  elseif type(params) ~= "table" then
    return {
      ok = false,
      error = {
        code = "INVALID_ARGS",
        message = "params must be a table, got " .. type(params),
        data = { arg = "params" },
      },
    }
  end

  -- request_sync can reenter dispatch, so keep the deadline on this call's stack.
  local deadline
  if type(remaining_ms) == "number" then
    deadline = vim.uv.hrtime() + remaining_ms * 1e6
  end
  local ok, res = pcall(fn, params, deadline)
  if ok then
    return { ok = true, result = res }
  end

  -- Expected errors are raised as error({ code = ..., message = ... }).
  -- Rebuild the table so only code, message and data cross the boundary,
  -- and message is always a string.
  if type(res) == "table" and type(res.code) == "string" then
    return {
      ok = false,
      error = {
        code = res.code,
        message = res.message ~= nil and tostring(res.message) or res.code,
        data = res.data,
      },
    }
  end
  -- Anything else is a bug in the plugin.
  return { ok = false, error = { code = "INTERNAL", message = tostring(res) } }
end

return M

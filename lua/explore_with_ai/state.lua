---@class explore_with_ai.state.Annotation: explore_with_ai.core.annot.Item
---@field buf integer

---@class explore_with_ai.state
---@field stack explore_with_ai.core.stack.Frame[]
---@field view? explore_with_ai.core.view.View
---@field win? integer
---@field current? { buf: integer, ranges: explore_with_ai.core.focus.AppliedRange[] }
---@field annotations table<integer, explore_with_ai.state.Annotation>
---@field next_annotation integer IDs are never reused
---@field hidden boolean whether the user has hidden the annotations
---@field drawn table<integer, explore_with_ai.core.annot.Drawn> by buffer, while it has annotations to show
local M = {
  stack = {},
  annotations = {},
  next_annotation = 1,
  hidden = false,
  drawn = {},
}

return M

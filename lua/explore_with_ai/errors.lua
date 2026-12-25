---@class explore_with_ai.errors
local M = {}

---@param code string
---@param message string
---@param data? table
---@return never
function M.raise(code, message, data)
  error({ code = code, message = message, data = data })
end

return M

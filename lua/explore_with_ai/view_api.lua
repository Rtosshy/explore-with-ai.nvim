--- Window and keymap lifecycle for the expanded view.
---@class explore_with_ai.view_api
local M = {}

local api = vim.api
local state = require("explore_with_ai.state")
local view = require("explore_with_ai.core.view")
local errors = require("explore_with_ai.errors")

local function map(buf, lhs, action)
  vim.keymap.set("n", lhs, function()
    local ok, err = pcall(action, require("explore_with_ai.api"))
    if not ok then
      vim.notify(
        "explore-with-ai: " .. (type(err) == "table" and err.message or tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end, { buffer = buf, silent = true })
end

local function expand_at_cursor(plugin, recursive)
  local cursor = api.nvim_win_get_cursor(0)
  local row = state.view.rows[cursor[1]]
  if row and row.folded then
    local next_view = view.unfold(state.view, cursor[1])
    view.draw(next_view)
    state.view = next_view
    api.nvim_win_set_cursor(0, { cursor[1], 0 })
    vim.cmd.redraw()
    return
  end
  local word = vim.fn.expand("<cword>")
  local matches = require("explore_with_ai.core.focus").find_symbol({ row.text }, 1, word)
  for i, m in ipairs(matches or {}) do
    if m[2] <= cursor[2] and cursor[2] < m[3] then
      return plugin.expand({
        symbol = word,
        line = row.lnum,
        id = view.id(row),
        occurrence = i,
        recursive = recursive,
      })
    end
  end
  errors.raise("SYMBOL_NOT_FOUND", "No word under the cursor")
end

local function mappings(buf)
  map(buf, "ze", expand_at_cursor)
  map(buf, "zE", function(plugin)
    expand_at_cursor(plugin, true)
  end)
  map(buf, "<CR>", expand_at_cursor)
  map(buf, "zc", function(plugin)
    plugin.collapse({ id = view.id(state.view.rows[vim.fn.line(".")]) })
  end)
  map(buf, "q", function(plugin)
    plugin.close_view()
  end)
  map(buf, "gd", function(plugin)
    plugin.jump_from_view()
  end)
  map(buf, "gs", function(plugin)
    local at = plugin.get_location({})
    vim.notify(("%s:%d (depth %d)"):format(at.file, at.line, at.view.depth))
  end)
end

---@param win integer
---@return table
function M.capture(win)
  local buf = api.nvim_win_get_buf(win)
  return {
    win = win,
    buf = buf,
    path = api.nvim_buf_get_name(buf),
    cursor = api.nvim_win_get_cursor(win),
    view = api.nvim_win_call(win, vim.fn.winsaveview),
    statuscolumn = vim.wo[win][0].statuscolumn,
  }
end

---@param win integer
---@param saved table
function M.restore(win, saved)
  api.nvim_win_call(win, function()
    vim.wo[win][0].statuscolumn = saved.statuscolumn
    vim.fn.winrestview(saved.view)
  end)
end

---@param win integer
---@return boolean
local function can_close_win(win)
  if not api.nvim_win_is_valid(win) then
    return false
  end
  local normal = 0
  for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win))) do
    if api.nvim_win_get_config(w).relative == "" then
      normal = normal + 1
      if normal > 1 then
        return true
      end
    end
  end
  return false
end

---@param v explore_with_ai.core.view.View
---@return boolean
function M.can_close_split(v)
  return v.layout == "split" and (not api.nvim_win_is_valid(v.win) or can_close_win(v.win))
end

---@param v explore_with_ai.core.view.View
---@return integer
function M.jump_target(v)
  if not M.can_close_split(v) then
    return v.win
  end
  if v.origin.win and api.nvim_win_is_valid(v.origin.win) then
    return v.origin.win
  end
  if api.nvim_win_is_valid(v.win) then
    for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(v.win))) do
      if w ~= v.win and api.nvim_win_get_config(w).relative == "" then
        return w
      end
    end
  end
  return api.nvim_get_current_win()
end

--- Do not let a failed BufEnter wipe the only copy of the view.
---@param win integer
---@param show fun(buf: integer)
---@param buf integer
local function switch(win, show, buf)
  local saved = M.capture(win)
  local old = saved.buf
  local hidden = vim.bo[old].bufhidden
  local current = api.nvim_get_current_win()
  local protect = hidden ~= "" and hidden ~= "hide"
  if protect then
    vim.bo[old].bufhidden = "hide"
  end
  local ok, err = pcall(api.nvim_win_call, win, function()
    show(buf)
  end)
  if api.nvim_win_is_valid(current) and current ~= api.nvim_get_current_win() then
    api.nvim_set_current_win(current)
  end
  local shown = api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == buf
    and api.nvim_buf_is_loaded(buf)
  if not shown and api.nvim_win_is_valid(win) and api.nvim_buf_is_loaded(old) then
    api.nvim_win_call(win, function()
      vim.cmd("noautocmd hide buffer " .. old)
      M.restore(win, saved)
    end)
  end
  if protect and api.nvim_buf_is_valid(old) then
    vim.bo[old].bufhidden = hidden
  end
  if not shown then
    error(ok and "Target window changed" or err, 0)
  end
end

---@param v explore_with_ai.core.view.View
---@param buf integer
local function open_split(v, buf)
  local origin_win = v.origin.win
  local current = api.nvim_get_current_win()
  local enter = current == origin_win
  local tab = api.nvim_win_get_tabpage(origin_win)
  local existing = {}
  for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
    existing[w] = true
  end
  local ok, res = pcall(api.nvim_open_win, buf, enter, { vertical = true, win = origin_win })
  local win = ok and res or nil
  if not win and api.nvim_tabpage_is_valid(tab) then
    for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
      if not existing[w] then
        win = w
        break
      end
    end
  end
  local shown = win ~= nil
    and api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == buf
    and api.nvim_buf_is_loaded(buf)
  if shown then
    local target_current = enter and win or current
    if api.nvim_win_is_valid(target_current) and target_current ~= api.nvim_get_current_win() then
      api.nvim_set_current_win(target_current)
    end
    v.win = win
    return
  end
  if api.nvim_win_is_valid(current) and current ~= api.nvim_get_current_win() then
    api.nvim_set_current_win(current)
  end
  if win and can_close_win(win) then
    api.nvim_win_close(win, true)
  end
  if api.nvim_win_is_valid(origin_win) then
    M.restore(origin_win, v.origin)
  end
  error(ok and "Target window changed" or res, 0)
end

---@param v explore_with_ai.core.view.View
---@param show fun(buf: integer)
function M.create(v, show)
  local buf = api.nvim_create_buf(false, true)
  local current = api.nvim_get_current_win()
  v.buf = buf
  local ok, err = pcall(function()
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].undolevels = -1
    vim.bo[buf].tabstop = vim.bo[v.origin.buf].tabstop
    -- FileType handlers would start language servers on the synthetic text.
    local ft = vim.bo[v.origin.buf].filetype
    api.nvim_buf_call(buf, function()
      vim.cmd.setlocal({ args = { "filetype=" .. ft }, mods = { noautocmd = true } })
    end)
    if vim.treesitter.highlighter.active[v.origin.buf] then
      vim.treesitter.start(buf, vim.treesitter.language.get_lang(ft))
    else
      vim.bo[buf].syntax = vim.bo[v.origin.buf].syntax
    end
    require("explore_with_ai").setup_view(buf)
    mappings(buf)
    view.draw(v)
    if v.layout == "split" then
      open_split(v, buf)
    else
      switch(v.win, show, buf)
    end
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
      vim.lsp.buf_detach_client(buf, client.id)
    end
    vim.wo[v.win][0].foldenable = false
    vim.wo[v.win][0].statuscolumn = "%=%{v:lua.require'explore_with_ai.api'.view_statuscolumn()}"
  end)
  if not ok then
    if v.layout == "split" then
      if v.win ~= v.origin.win then
        if api.nvim_win_is_valid(current) and current ~= api.nvim_get_current_win() then
          api.nvim_set_current_win(current)
        end
        if can_close_win(v.win) then
          api.nvim_win_close(v.win, true)
        end
        if api.nvim_win_is_valid(v.origin.win) then
          M.restore(v.origin.win, v.origin)
        end
      end
    elseif api.nvim_win_is_valid(v.win) and api.nvim_win_get_buf(v.win) == buf then
      api.nvim_win_call(v.win, function()
        vim.cmd("noautocmd hide buffer " .. v.origin.buf)
        M.restore(v.win, v.origin)
      end)
    end
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
    error(err, 0)
  end
end

---@param v explore_with_ai.core.view.View
function M.close_split(v)
  local origin_win = v.origin.win
  if origin_win and api.nvim_win_is_valid(origin_win) then
    if api.nvim_get_current_win() ~= origin_win then
      api.nvim_set_current_win(origin_win)
    end
    state.win = origin_win
  elseif state.win == v.win then
    state.win = nil
  end
  if can_close_win(v.win) then
    api.nvim_win_close(v.win, true)
  end
  if api.nvim_buf_is_valid(v.buf) then
    api.nvim_buf_delete(v.buf, { force = true })
  end
  state.view = nil
end

---@param v explore_with_ai.core.view.View
---@param show fun(buf: integer)
---@param buf integer
---@param dest_win? integer
function M.leave(v, show, buf, dest_win)
  local target_win = dest_win or v.win
  switch(target_win, show, buf)
  if target_win ~= v.win then
    if api.nvim_get_current_win() ~= target_win then
      api.nvim_set_current_win(target_win)
    end
    state.win = target_win
    if can_close_win(v.win) then
      api.nvim_win_close(v.win, true)
    end
  end
  if api.nvim_buf_is_valid(v.buf) then
    api.nvim_buf_delete(v.buf, { force = true })
  end
  state.view = nil
end

return M

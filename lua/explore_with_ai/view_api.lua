--- Window and keymap lifecycle for the expanded view.
---@class explore_with_ai.view_api
local M = {}

local api = vim.api
local state = require("explore_with_ai.state")
local view = require("explore_with_ai.core.view")

local function run(action)
  local ok, err = pcall(action, require("explore_with_ai.api"))
  if not ok then
    vim.notify(
      "explore-with-ai: " .. (type(err) == "table" and err.message or tostring(err)),
      vim.log.levels.ERROR
    )
  end
end

---@param recursive? boolean
function M.expand(recursive)
  run(function(plugin)
    plugin.expand_at_cursor(recursive)
  end)
end

local function show_which_key()
  local show = require("which-key").show
  if type(show) ~= "function" then
    return false
  end
  show({ global = false })
  return true
end

local function help(maps)
  local ok, shown = pcall(show_which_key)
  if ok and shown then
    return
  end

  local lines, width = {}, 0
  for _, map in ipairs(maps) do
    local line = ("  %-5s %s  "):format(map.lhs, map.desc)
    lines[#lines + 1] = line
    width = math.max(width, #line)
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, true, lines)
  vim.bo[buf].modifiable = false
  width = math.min(width, math.max(1, vim.o.columns - 2))
  local height = math.min(#lines, math.max(1, vim.o.lines - 4))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height - 2) / 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
  })
  vim.wo[win].winfixbuf = true
  local function close()
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      api.nvim_win_close(win, true)
    end
  end
  for _, lhs in ipairs({ "q", "<Esc>", "g?" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf, silent = true, desc = "Close help" })
  end
  api.nvim_create_autocmd("WinLeave", {
    group = api.nvim_create_augroup("explore_with_ai_view_help", { clear = true }),
    buffer = buf,
    once = true,
    callback = vim.schedule_wrap(close),
  })
end

local function mappings(buf)
  local maps = {}
  local function add(lhs, desc, action)
    maps[#maps + 1] = { lhs = lhs, desc = desc, action = action }
  end
  local function expand(plugin)
    plugin.expand_at_cursor()
  end
  add("ze", "Expand the call or unfold hidden lines", expand)
  add("<CR>", "Expand the call or unfold hidden lines", expand)
  add("zE", "Expand calls recursively", function(plugin)
    plugin.expand_at_cursor(true)
  end)
  add("zc", "Close the innermost expansion", function(plugin)
    plugin.collapse_at_cursor()
  end)
  add("q", "Close the view", function(plugin)
    plugin.close_at_cursor()
  end)
  add("gd", "Go to the definition", function(plugin)
    plugin.jump_from_view()
  end)
  add("gs", "Show the source file, line and depth", function(plugin)
    vim.notify(plugin.source_at_cursor())
  end)
  add("g?", "Show view keys", function()
    help(maps)
  end)
  for _, map in ipairs(maps) do
    vim.keymap.set("n", map.lhs, function()
      run(map.action)
    end, { buffer = buf, silent = true, desc = map.desc })
  end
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

---@param v explore_with_ai.core.view.View
---@return integer?
function M.track(v)
  local win = v.win
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= v.buf then
    local wins = vim.fn.win_findbuf(v.buf)
    local current = api.nvim_get_current_win()
    win = vim.list_contains(wins, current) and current or wins[1]
    if not win then
      return nil
    end
    if state.view and state.view.buf == v.buf then
      state.win = win
      state.view.win = win
    end
    v.win = win
  end
  return win
end

---@param win integer
---@return boolean
local function can_close_win(win)
  if not api.nvim_win_is_valid(win) then
    return false
  end
  for _, w in ipairs(api.nvim_list_wins()) do
    if w ~= win and api.nvim_win_get_config(w).relative == "" then
      return true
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
---@param show fun(buf: integer, restoring?: boolean)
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
      show(old, true)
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

-- An autocmd can redirect the split. Even a non-forced close can
-- discard that buffer's contents when bufhidden is set to wipe.
local function can_rollback_split(win, buf)
  if not win or not can_close_win(win) then
    return false
  end
  local shown = api.nvim_win_get_buf(win)
  local options = vim.bo[shown]
  return shown == buf
    or (not options.modified and (options.bufhidden == "" or options.bufhidden == "hide"))
end

---@param v explore_with_ai.core.view.View
---@param buf integer
local function open_split(v, buf)
  local origin_win = v.origin.win
  local current = api.nvim_get_current_win()
  local enter = current == origin_win
  local tab = api.nvim_win_get_tabpage(origin_win)
  -- Closing a failed split can equalize previously uneven windows.
  local sizes = enter and vim.fn.winrestcmd()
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
  if can_rollback_split(win, buf) then
    api.nvim_win_close(win, false)
    if sizes and api.nvim_get_current_tabpage() == tab and vim.fn.winrestcmd() ~= sizes then
      vim.cmd(sizes)
    end
  end
  if api.nvim_win_is_valid(origin_win) then
    M.restore(origin_win, v.origin)
  end
  error(ok and "Target window changed" or res, 0)
end

---@package
---@param base string
---@param taken table<string, boolean>
---@return string
function M._available_name(base, taken)
  local name, suffix = base, 2
  while taken[name] do
    name = base .. "#" .. suffix
    suffix = suffix + 1
  end
  return name
end

local function name_buffer(v)
  local label = v.origin.name
  if not label or label == "" or label:find("[\r\n]") then
    label = vim.fn.fnamemodify(v.origin.path, ":t") .. ":" .. v.rows[1].lnum
  end
  local taken = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    taken[api.nvim_buf_get_name(buf)] = true
  end
  local name = M._available_name("ewai://" .. label, taken)
  api.nvim_buf_call(v.buf, function()
    vim.cmd.file({
      args = { name },
      magic = { file = false, bar = false },
      mods = { noautocmd = true, keepalt = true, silent = true },
    })
  end)
end

local function configure_window(win)
  vim.wo[win][0].foldenable = false
  vim.wo[win][0].statuscolumn = "%=%{v:lua.require'explore_with_ai.api'.view_statuscolumn()}"
end

-- :edit detaches the highlighter on BufUnload and clears syntax groups
-- without clearing the syntax option. Reapply the original mode on every read.
local function highlight(v)
  if v.origin.language then
    vim.treesitter.start(v.buf, v.origin.language)
  else
    vim.bo[v.buf].syntax = v.origin.syntax
  end
end

---@param buf integer
function M.reload(buf)
  local v = state.view
  if not v or v.buf ~= buf then
    return
  end
  vim.bo[buf].buflisted = false
  view.draw(v)
  highlight(v)
  M.track(v)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    configure_window(win)
  end
end

---@param v explore_with_ai.core.view.View
---@param show fun(buf: integer, restoring?: boolean)
function M.create(v, show)
  local buf = api.nvim_create_buf(false, true)
  local current = api.nvim_get_current_win()
  v.buf = buf
  local ok, err = pcall(function()
    -- A failed rename must not prevent opening an unnamed view.
    pcall(name_buffer, v)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].undolevels = -1
    vim.bo[buf].tabstop = vim.bo[v.origin.buf].tabstop
    -- FileType handlers would start language servers on the synthetic text.
    local ft = vim.bo[v.origin.buf].filetype
    api.nvim_buf_call(buf, function()
      vim.cmd.setlocal({ args = { "filetype=" .. ft }, mods = { noautocmd = true } })
    end)
    if vim.treesitter.highlighter.active[v.origin.buf] then
      v.origin.language = vim.treesitter.language.get_lang(ft)
    else
      v.origin.syntax = vim.bo[v.origin.buf].syntax
    end
    highlight(v)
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
    if not M.track(v) then
      error("Target window changed")
    end
    configure_window(v.win)
  end)
  if not ok then
    if v.layout == "split" then
      if v.win ~= v.origin.win then
        if api.nvim_win_is_valid(current) and current ~= api.nvim_get_current_win() then
          api.nvim_set_current_win(current)
        end
        if M.track(v) and can_close_win(v.win) then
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
---@param replacing? boolean
function M.close_split(v, replacing)
  local origin_win = v.origin.win
  if not replacing and origin_win and api.nvim_win_is_valid(origin_win) then
    if api.nvim_get_current_win() ~= origin_win then
      api.nvim_set_current_win(origin_win)
    end
    state.win = origin_win
  elseif not replacing and state.win == v.win then
    state.win = nil
  end
  if M.track(v) and can_close_win(v.win) then
    api.nvim_win_close(v.win, true)
  end
  if api.nvim_buf_is_valid(v.buf) then
    api.nvim_buf_delete(v.buf, { force = true })
  end
end

---@param v explore_with_ai.core.view.View
---@param show fun(buf: integer, restoring?: boolean)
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
    if M.track(v) and can_close_win(v.win) then
      api.nvim_win_close(v.win, true)
    end
  end
  if api.nvim_buf_is_valid(v.buf) then
    api.nvim_buf_delete(v.buf, { force = true })
  end
end

return M

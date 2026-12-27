---@class explore_with_ai.api
local M = {}

local nvim = vim.api
local annot = require("explore_with_ai.core.annot")
local args = require("explore_with_ai.core.args")
local errors = require("explore_with_ai.errors")
local nav = require("explore_with_ai.core.nav")
local scope = require("explore_with_ai.core.scope")
local stack = require("explore_with_ai.core.stack")
local state = require("explore_with_ai.state")
local text = require("explore_with_ai.core.text")

local view = require("explore_with_ai.core.view")
local window = require("explore_with_ai.view_api")

-- BufWipeout can be suppressed by :noautocmd or a non-nested autocmd.
local function current_view()
  local v = state.view
  if v and (not nvim.nvim_buf_is_valid(v.buf) or not window.track(v)) then
    M.forget_view(v.buf)
    return nil
  end
  return v
end

local function guard_view()
  if current_view() then
    errors.raise("VIEW_OPEN", "Close the expanded view first")
  end
end

local function optional(value)
  if value ~= vim.NIL then
    return value
  end
  return nil
end

-- Unlike `or`, this does not take false for an omitted argument.
local function default(value, fallback)
  value = optional(value)
  if value == nil then
    return fallback
  end
  return value
end

local function invalid(arg, reason)
  errors.raise("INVALID_ARGS", arg .. ": " .. reason, { arg = arg })
end

local function integer(arg, value, max)
  if type(value) ~= "number" or value % 1 ~= 0 or value < 1 then
    invalid(arg, "expected a positive integer, got " .. tostring(value))
  end
  if max and value > max then
    invalid(arg, ("expected a line between 1 and %d, got %s"):format(max, value))
  end
  return value
end

local function bounds(prefix, params, total, default_end)
  local first = integer(prefix .. "start", params.start, total)
  local last = optional(params["end"])
  if default_end and last == nil then
    last = first
  end
  integer(prefix .. "end", last, total)
  if last < first then
    invalid(prefix .. "end", "must be at least " .. first)
  end
  return first, last
end

local function active_view()
  local v = current_view()
  if not v then
    errors.raise("NO_VIEW", "No expanded view is open")
  end
  return v
end

-- Commit the choice only after the operation succeeds.
local function target()
  local v = current_view()
  if v then
    return v.win
  end
  if state.win and nvim.nvim_win_is_valid(state.win) then
    return state.win
  end
  local current = nvim.nvim_get_current_win()
  if nvim.nvim_win_get_config(current).relative == "" then
    return current
  end
  for _, win in ipairs(nvim.nvim_tabpage_list_wins(0)) do
    if nvim.nvim_win_get_config(win).relative == "" then
      return win
    end
  end
  return current
end

local function cwd()
  return vim.fn.getcwd(-1, -1)
end

local function absolute(file)
  if type(file) ~= "string" or file == "" or file:find("%z") then
    invalid("file", "expected a non-empty path")
  end
  if not vim.startswith(file, "/") and not vim.startswith(file, "~/") and file ~= "~" then
    file = vim.fs.joinpath(cwd(), file)
  end
  -- normalize() drops "dir/.." without looking whether dir is a symlink.
  if ("/" .. file .. "/"):find("/../", 1, true) then
    file = vim.fn.fnamemodify(file, ":p")
    return vim.uv.fs_realpath(file) or file
  end
  return vim.fs.normalize(file, { expand_env = false })
end

local function display(path)
  if path == "" then
    return ""
  end
  local prefix = cwd()
  if not vim.endswith(prefix, "/") then
    prefix = prefix .. "/"
  end
  if vim.startswith(path, prefix) then
    local relative = path:sub(#prefix + 1)
    if vim.startswith(relative, "~/") or relative == "~" then
      return "./" .. relative
    end
    return relative
  end
  return path
end

local function filename(buf)
  return display(nvim.nvim_buf_get_name(buf))
end

local function position(win)
  local buf = nvim.nvim_win_get_buf(win)
  local cursor = nvim.nvim_win_get_cursor(win)
  local symbol = nav.enclosing_function(buf, cursor[1], cursor[2])
  return {
    file = filename(buf),
    line = cursor[1],
    col = cursor[2] + 1,
    symbol = symbol and text.utf8(symbol),
  }
end

local function current_focus()
  local current = state.current
  if not current or not nvim.nvim_buf_is_loaded(current.buf) then
    state.current = nil
    return nil
  end
  local ranges = {}
  local focus = require("explore_with_ai.core.focus")
  for i in ipairs(current.ranges) do
    ranges[i] = focus.range_at(current.buf, i)
    if not ranges[i] then
      state.current = nil
      return nil
    end
  end
  return { file = filename(current.buf), ranges = ranges }
end

--- The IDs of the annotations, oldest first. Forgets those whose buffer was
--- unloaded: their marks are gone, and Neovim would hand out the same mark IDs
--- again.
local function annotation_ids(buf)
  local ids = {}
  for id, item in pairs(state.annotations) do
    if not annot.line(item.buf, item.extmark_id) then
      state.annotations[id] = nil
    elseif buf == nil or item.buf == buf then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  return ids
end

local function source_file(v, row)
  local id = view.id(row)
  return display(id == 0 and v.origin.path or v.expansions[id].path)
end

---@param params table
---@return table
function M.get_location(params)
  local win = target()
  local result
  if state.view then
    local v = state.view
    local cursor = nvim.nvim_win_get_cursor(v.win)
    local row = v.rows[cursor[1]]
    local id = view.id(row)
    result = {
      file = source_file(v, row),
      line = row.lnum,
      col = cursor[2] + 1,
      symbol = nvim.nvim_buf_is_loaded(row.buf)
          and nav.enclosing_function(row.buf, row.lnum, cursor[2])
        or nil,
      view = { id = id, depth = #row.path, expansions = vim.tbl_count(v.expansions) },
    }
  else
    result = position(win)
  end
  result.word = nvim.nvim_win_call(win, function()
    -- expand() raises E348 on an empty line.
    local ok, word = pcall(vim.fn.expand, "<cword>")
    if ok and word ~= "" then
      return text.utf8(word)
    end
  end)
  result.focus = current_focus()
  result.annotations = #annotation_ids()
  result.depth = #state.stack
  state.win = win
  return result
end

local function unreadable(path)
  errors.raise("FILE_NOT_FOUND", "Cannot read " .. path, { file = display(path) })
end

local function read_file(path)
  local lines = nav.file_lines(path)
  if not lines then
    unreadable(path)
  end
  return lines
end

local function read_source(win, file)
  if file == nil then
    return nvim.nvim_win_get_buf(win)
  end
  local path = absolute(file)
  local buf = nav.loaded_buffer(path)
  if buf then
    return buf
  end
  return nil, read_file(path), path
end

---@param params table
---@return table
function M.read_range(params)
  if optional(params.file) == nil then
    guard_view()
  end
  local first, last = bounds("", params)
  local win = target()
  local buf, lines, path = read_source(win, optional(params.file))
  local total = buf and nvim.nvim_buf_line_count(buf) or #lines
  integer("start", first, total)
  last = math.min(last, total)
  local finish = math.min(last, first + 499)
  local result = {
    file = buf and filename(buf) or display(path),
    start = first,
    ["end"] = finish,
    total = total,
    lines = buf and nvim.nvim_buf_get_lines(buf, first - 1, finish, true)
      or vim.list_slice(lines, first, finish),
    next = finish < last and finish + 1 or nil,
  }
  if buf then
    for i, line in ipairs(result.lines) do
      result.lines[i] = text.utf8(line)
    end
  end
  state.win = win
  return result
end

local function check_symbol(arg, symbol)
  if type(symbol) ~= "string" or symbol == "" or symbol:find("[\r\n%z]") then
    invalid(arg, "expected a non-empty single-line string")
  end
end

local function validate_range(range, arg, total)
  if type(range) ~= "table" then
    invalid(arg, "expected a range")
  end
  local first, last = bounds(arg .. ".", range, total, true)
  local symbol = optional(range.symbol)
  local occurrence = optional(range.occurrence)
  if symbol ~= nil then
    check_symbol(arg .. ".symbol", symbol)
  end
  if occurrence ~= nil then
    integer(arg .. ".occurrence", occurrence)
    if not symbol then
      invalid(arg .. ".occurrence", "requires a symbol")
    end
  end
  return { start = first, ["end"] = last, symbol = symbol, occurrence = occurrence }
end

local function validate_ranges(ranges, arg, win)
  if type(ranges) ~= "table" or not vim.islist(ranges) or #ranges == 0 then
    invalid(arg, "expected a non-empty list")
  end
  local buf = nvim.nvim_win_get_buf(win)
  local total = nvim.nvim_buf_line_count(buf)
  local valid = {}
  for i, range in ipairs(ranges) do
    valid[i] = validate_range(range, ("%s[%d]"):format(arg, i), total)
  end
  local found, miss = require("explore_with_ai.core.focus").resolve(buf, valid)
  if not found then
    errors.raise("SYMBOL_NOT_FOUND", "Symbol not found: " .. miss.symbol, miss)
  end
  return valid
end

-- The ranges must have passed validate_ranges() or name no symbol.
local function apply(win, ranges)
  local result = assert(require("explore_with_ai.core.focus").apply(win, ranges))
  local buf = nvim.nvim_win_get_buf(win)
  state.win = win
  return { file = filename(buf), ranges = result.ranges }
end

---@param params table
---@return table
function M.focus(params)
  guard_view()
  local win = target()
  return apply(win, validate_ranges(params.ranges, "ranges", win))
end

local function drop_focus()
  require("explore_with_ai.core.focus").clear()
end

local function clear(win)
  drop_focus()
  state.win = win
  vim.cmd.redraw()
end

---@param params table
---@return table
function M.clear_focus(params)
  clear(target())
  return vim.empty_dict()
end

-- Neovim asks what to do when a loaded file changed on disk, which would block
-- the RPC. A FileChangedShell handler that chooses nothing keeps the buffer.
-- With 'autoread', an unmodified buffer is reloaded without that event.
local function settle_disk_change(buf)
  local id = nvim.nvim_create_autocmd("FileChangedShell", {
    buffer = buf,
    callback = function()
      vim.v.fcs_choice = ""
      if vim.v.fcs_reason == "conflict" then
        local file = vim.fs.basename(nvim.nvim_buf_get_name(buf))
        vim.schedule(function()
          local text = file .. " changed on disk. Kept unsaved changes."
          -- A message that needs a second line would make Neovim wait for Enter.
          if vim.fn.strdisplaywidth(text) > vim.v.echospace then
            text = vim.fn.strcharpart("A file changed on disk.", 0, vim.v.echospace)
          end
          vim.notify(text, vim.log.levels.WARN)
        end)
      end
    end,
  })
  -- An error from a user's autocmd does not matter here: the buffer stays usable.
  pcall(vim.cmd, "silent checktime " .. buf)
  nvim.nvim_del_autocmd(id)
end

local function with_swap_choice(fn, ...)
  -- Neovim would ask about a leftover swap file. The event ignores
  -- buffer-local autocmds. Keep a choice made by an earlier handler: Neovim's
  -- own one covers a file that is open in another running Neovim.
  local id = nvim.nvim_create_autocmd("SwapExists", {
    callback = function()
      if vim.v.swapchoice == "" then
        vim.v.swapchoice = "o"
      end
    end,
  })
  local ok, err = pcall(fn, ...)
  nvim.nvim_del_autocmd(id)
  return ok, err
end

-- Shows `buf` in the current window, loading it there if needed: a user's
-- FileType and BufReadPost autocmds set window options and restore the cursor,
-- which would be lost if the file were loaded anywhere else.
local function show_buffer(buf, restoring)
  local old = nvim.nvim_get_current_buf()
  if old == buf then
    vim.cmd("normal! m'")
    return
  end

  -- :hide alone cannot override a 'bufhidden' that would destroy unsaved text.
  local hidden = vim.bo[old].bufhidden
  local protect = vim.bo[old].modified and hidden ~= "" and hidden ~= "hide"
  if protect then
    vim.bo[old].bufhidden = "hide"
  end
  -- :buffer records the jump. :hide preserves edits even with 'nohidden'.
  local modifiers = restoring and "noautocmd keepjumps " or ""
  local ok, err = with_swap_choice(vim.cmd, modifiers .. "silent hide buffer " .. buf)
  if protect and nvim.nvim_buf_is_valid(old) then
    vim.bo[old].bufhidden = hidden
  end
  -- A user's autocmd can raise after the buffer is shown, so judge by the outcome.
  if nvim.nvim_get_current_buf() ~= buf or not nvim.nvim_buf_is_loaded(buf) then
    error(ok and "Neovim did not show buffer " .. buf or err, 0)
  end
end

-- Refuse before anything is loaded or changed.
local function check_pinned(win, buf)
  local shown = nvim.nvim_win_get_buf(win)
  if shown ~= buf and vim.wo[win].winfixbuf then
    local file = filename(shown)
    errors.raise(
      "WINDOW_FIXED",
      ("Window is pinned to %s. Close that window or unset 'winfixbuf'."):format(
        file ~= "" and file or "[No Name]"
      )
    )
  end
end

local function prepare(path, line)
  local buf = nav.loaded_buffer(path)
  local lines
  if buf then
    settle_disk_change(buf)
  else
    lines = read_file(path)
  end
  local total = buf and nvim.nvim_buf_line_count(buf) or #lines
  if line then
    integer("line", line, total)
  end
  return buf, lines, total
end

local function show(win, buf, path)
  buf = buf or vim.fn.bufadd(path)
  nvim.nvim_win_call(win, function()
    show_buffer(buf)
  end)
  vim.bo[buf].buflisted = true
  return buf
end

local function move(win, line, col)
  nvim.nvim_win_set_cursor(win, { line, col })
  vim.cmd.redraw()
end

local function find(source, ranges, symbol, occurrence)
  local match, found = nav.find_symbol(source, ranges, symbol, occurrence)
  if not match then
    errors.raise(
      "SYMBOL_NOT_FOUND",
      "Symbol not found: " .. symbol,
      { symbol = symbol, found = found }
    )
  end
  return match[1], match[2]
end

---@param params table
---@return table
function M.open(params)
  guard_view()
  local path = absolute(params.file)
  local line = optional(params.line)
  if line ~= nil then
    integer("line", line)
  end
  local symbol = optional(params.symbol)
  if symbol ~= nil then
    check_symbol("symbol", symbol)
  end
  local win = target()
  check_pinned(win, nav.loaded_buffer(path))
  local buf, lines, total = prepare(path, line)
  local col
  if symbol then
    line, col = find(buf or lines, { { start = line or 1, ["end"] = line or total } }, symbol, 1)
  end
  buf = show(win, buf, path)
  if line then
    -- Autocmds may have changed the text while the file was loading.
    line = math.min(line, nvim.nvim_buf_line_count(buf))
    apply(win, { { start = line } })
    local text = nvim.nvim_buf_get_lines(buf, line - 1, line, true)[1]
    move(win, line, col or (text:find("%S") or 1) - 1)
  else
    clear(win)
  end
  return position(win)
end

-- Leave time for loading and rendering before MCP's 10-second deadline.
local MAX_LSP_TIMEOUT_MS = 8000

local function lsp_timeout(deadline)
  local timeout = integer("lsp_timeout_ms", require("explore_with_ai").config.lsp_timeout_ms)
  if deadline then
    local remaining = math.floor((deadline - vim.uv.hrtime()) / 1e6)
    timeout = math.min(timeout, math.max(1, remaining - 1000))
  end
  return math.min(timeout, MAX_LSP_TIMEOUT_MS)
end

-- The AI already got an error, so the screen must stay as it is.
local function check_deadline(deadline)
  if deadline and vim.uv.hrtime() >= deadline then
    errors.raise("LSP_TIMEOUT", "Definition lookup exceeded the RPC deadline")
  end
end

local function call_site(win, params, deadline)
  local buf = nvim.nvim_win_get_buf(win)
  check_symbol("symbol", params.symbol)
  local occurrence = optional(params.occurrence)
  if occurrence ~= nil then
    integer("occurrence", occurrence)
  end
  local line = optional(params.line)
  local ranges
  if line ~= nil then
    integer("line", line, nvim.nvim_buf_line_count(buf))
  elseif state.current and state.current.buf == buf then
    ranges = state.current.ranges
  else
    line = nvim.nvim_win_get_cursor(win)[1]
  end
  local row, col = find(buf, ranges or { { start = line } }, params.symbol, occurrence or 1)
  return buf, row, col, lsp_timeout(deadline)
end

local function snippets(items, texts)
  local result = {}
  for i, item in ipairs(items) do
    result[i] = { file = display(item.path), line = item.line, text = texts[item] }
  end
  return result
end

---@param params table
---@param deadline? number Monotonic time in nanoseconds.
---@return table
function M.references(params, deadline)
  guard_view()
  local win = target()
  local buf, line, col, timeout = call_site(win, params, deadline)
  local items, texts, total = nav.references(buf, line, col, timeout, display)
  state.win = win
  return { references = snippets(items, texts), total = total }
end

local hide_commands = { wipe = "bwipeout", delete = "bdelete", unload = "bunload" }

-- Defer destructive policies until the caller is no longer needed for rollback.
local function protect_caller(buf)
  local hidden = vim.bo[buf].bufhidden
  if hide_commands[hidden] then
    vim.bo[buf].bufhidden = "hide"
    return hidden
  end
end

local function restore_policy(buf, hidden, success)
  if not hidden or not nvim.nvim_buf_is_valid(buf) then
    return
  end
  vim.bo[buf].bufhidden = hidden
  if success and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
    vim.cmd("silent " .. hide_commands[hidden] .. " " .. buf)
  end
end

---@param params table
---@param deadline? number Monotonic time in nanoseconds.
---@return table
function M.step_in(params, deadline)
  guard_view()
  local win = target()
  local buf, line, col, timeout = call_site(win, params, deadline)
  local tick = nvim.nvim_buf_get_changedtick(buf)
  local items, texts = nav.definition(buf, line, col, timeout)
  if #items == 0 then
    errors.raise("NO_DEFINITION", "No definition for " .. params.symbol)
  elseif #items > 1 then
    errors.raise(
      "AMBIGUOUS",
      "Multiple definitions for " .. params.symbol,
      { candidates = snippets(items, texts) }
    )
  end
  local dest = items[1]
  check_pinned(win, nav.loaded_buffer(dest.path))
  local target_buf = prepare(dest.path, dest.line)
  -- request_sync processes events while waiting.
  if nvim.nvim_win_get_buf(win) ~= buf or nvim.nvim_buf_get_changedtick(buf) ~= tick then
    errors.raise("INTERNAL", "Caller changed during definition lookup. Call nvim_step_in again.")
  end
  check_deadline(deadline)
  local current, previous_win = state.current, state.win
  local frame = stack.capture(win, line, col, current)
  local hidden
  local ok, result = pcall(function()
    if target_buf ~= buf then
      hidden = protect_caller(buf)
    end
    local shown = show(win, target_buf, dest.path)
    table.insert(state.stack, frame)
    local row = math.min(dest.line, nvim.nvim_buf_line_count(shown))
    local first, last = nav.function_range(shown, row, dest.col)
    apply(win, { { start = first, ["end"] = last } })
    move(win, row, dest.col)
    local result = M.read_range({ start = first, ["end"] = last })
    local at = position(win)
    result.line, result.col, result.symbol = at.line, at.col, at.symbol or params.symbol
    result.depth = #state.stack
    return result
  end)
  pcall(restore_policy, buf, hidden, ok)
  if ok then
    return result
  end

  -- Cleanup is best effort: autocmds may have closed the window or wiped a buffer.
  if state.stack[#state.stack] == frame then
    table.remove(state.stack)
  end
  pcall(stack.release, frame)
  pcall(nvim.nvim_win_call, win, function()
    if nvim.nvim_get_current_buf() ~= buf then
      settle_disk_change(buf)
      show_buffer(buf, true)
    end
    vim.fn.winrestview(frame.view)
  end)
  state.current, state.win = current, previous_win
  pcall(function()
    local focus = require("explore_with_ai.core.focus")
    if current then
      focus.draw(current.buf, current.ranges)
    else
      focus.clear()
    end
    vim.cmd.redraw()
  end)
  error(result, 0)
end

---@param params table
---@return table
function M.step_out(params)
  guard_view()
  local frame = state.stack[#state.stack]
  if not frame then
    errors.raise("STACK_EMPTY", "No caller to return to")
  end
  local win = target()
  local buf = frame.buf
  if not nvim.nvim_buf_is_loaded(buf) then
    buf = frame.path ~= "" and nav.loaded_buffer(frame.path) or nil
    if not buf and not nav.readable(frame.path) then
      table.remove(state.stack)
      unreadable(frame.path)
    end
  end
  check_pinned(win, buf)
  if buf then
    settle_disk_change(buf)
  end
  buf = show(win, buf, frame.path)
  table.remove(state.stack)
  local view, ranges = stack.restore(frame, buf, win)
  if #ranges > 0 then
    require("explore_with_ai.core.focus").draw(buf, ranges)
  else
    drop_focus()
  end
  state.win = win
  nvim.nvim_win_call(win, function()
    vim.fn.winrestview(view)
  end)
  vim.cmd.redraw()
  local result = position(win)
  result.depth = #state.stack
  result.focus = current_focus()
  return result
end

---@param buf? integer only this buffer
function M.redraw_annotations(buf)
  local items = {}
  for _, id in ipairs(annotation_ids(buf)) do
    local item = state.annotations[id]
    items[item.buf] = items[item.buf] or {}
    table.insert(items[item.buf], item)
  end
  -- A buffer that just lost its last annotation still has to be cleaned up.
  if buf and not items[buf] then
    items[buf] = {}
  end
  for each, list in pairs(items) do
    if state.hidden or #list == 0 then
      annot.erase(each)
      state.drawn[each] = nil
    else
      state.drawn[each] = annot.draw(each, list, state.win, state.drawn[each])
    end
  end
end

--- Called on every redraw, so it has to be fast.
---@param buf integer
---@return boolean
function M.annotations_are_stale(buf)
  if not nvim.nvim_buf_is_loaded(buf) then
    state.drawn[buf] = nil
  end
  local drawn = state.drawn[buf]
  return drawn ~= nil and annot.is_stale(buf, drawn, state.win)
end

local function check_text(text, position)
  if type(text) ~= "string" or not text:find("%S") or text:find("%z") then
    invalid("text", "expected text that is not blank")
  end
  if position == "eol" and text:find("[\r\n]") then
    invalid("text", "expected a single line for eol")
  end
  return text
end

local function find_annotation(id)
  integer("id", id)
  local item = state.annotations[id]
  if not item or not annot.line(item.buf, item.extmark_id) then
    invalid("id", ("no annotation %d"):format(id))
  end
  return item
end

local function describe(id)
  local item = state.annotations[id]
  return {
    id = id,
    file = filename(item.buf),
    line = annot.line(item.buf, item.extmark_id),
    position = item.position,
  }
end

-- Tells the AI not to point at something the user cannot see.
local function with_hidden(result)
  result.hidden = state.hidden or nil
  return result
end

---@param params table
---@return table
function M.annotate(params)
  guard_view()
  local line = integer("line", params.line)
  local position = default(params.position, "above")
  local text = check_text(params.text, position)
  if position ~= "above" and position ~= "below" and position ~= "eol" then
    invalid("position", 'expected "above", "below" or "eol"')
  end
  local win = target()
  local buf = nvim.nvim_win_get_buf(win)
  integer("line", line, nvim.nvim_buf_line_count(buf))
  local focus = optional(params.focus)
  if focus ~= nil and type(focus) ~= "table" then
    invalid("focus", "expected an object with ranges")
  end
  local ranges = focus and validate_ranges(focus.ranges, "focus.ranges", win)

  annotation_ids() -- before new marks can take the IDs of lost ones
  local id = state.next_annotation
  state.next_annotation = id + 1
  state.annotations[id] = {
    id = id,
    buf = buf,
    extmark_id = annot.track(buf, line),
    text = text,
    position = position,
  }
  state.win = win
  annot.open_folds(win, line)
  annot.define_highlights() -- setup() may not have run
  M.redraw_annotations(buf)
  -- After drawing, so that the annotation's height counts for the view.
  if ranges then
    apply(win, ranges)
  end
  vim.cmd.redraw()
  return with_hidden(describe(id))
end

---@param params table
---@return table
function M.update_annotation(params)
  local item = find_annotation(params.id)
  item.text = check_text(params.text, item.position)
  M.redraw_annotations(item.buf)
  vim.cmd.redraw()
  return with_hidden(describe(params.id))
end

local function remove(ids)
  local bufs = {}
  for _, id in ipairs(ids) do
    local item = state.annotations[id]
    annot.untrack(item.buf, item.extmark_id)
    state.annotations[id] = nil
    bufs[item.buf] = true
  end
  for buf in pairs(bufs) do
    M.redraw_annotations(buf)
  end
  vim.cmd.redraw()
  return { removed = #ids }
end

---@param params table
---@return table
function M.remove_annotation(params)
  find_annotation(params.id)
  return remove({ params.id })
end

---@param params table
---@return table
function M.list_annotations(params)
  local list = {}
  for i, id in ipairs(annotation_ids()) do
    list[i] = describe(id)
    list[i].text = state.annotations[id].text
  end
  return { annotations = list, hidden = state.hidden }
end

local function check_scope(value, allowed, fallback)
  value = default(value, fallback or "all")
  if not vim.list_contains(allowed, value) then
    invalid("scope", "expected one of " .. table.concat(allowed, ", "))
  end
  return value
end

---@param params table
---@return table
function M.clear_annotations(params)
  local scope = check_scope(params.scope, { "buffer", "all" })
  return remove(annotation_ids(scope == "buffer" and nvim.nvim_win_get_buf(target()) or nil))
end

---@param params table
---@return table
function M.clear(params)
  local scope = check_scope(params.scope, { "focus", "annotations", "all" })
  if scope ~= "annotations" then
    drop_focus()
  end
  return remove(scope == "focus" and {} or annotation_ids())
end

--- Hides or shows all annotations without forgetting them. For the user's
--- keymap, not for the AI.
---@return boolean hidden
function M.toggle_annotations()
  state.hidden = not state.hidden
  M.redraw_annotations()
  vim.cmd.redraw()
  return state.hidden
end

local function restore_target(v)
  local previous = v.origin.previous_win
  if previous and nvim.nvim_win_is_valid(previous) then
    state.win = previous
  elseif nvim.nvim_win_is_valid(v.origin.win) then
    state.win = v.origin.win
  elseif state.win and not nvim.nvim_win_is_valid(state.win) then
    state.win = nil
  end
end

---@param buf integer
function M.forget_view(buf)
  local v = state.view
  if not v or v.buf ~= buf then
    return
  end
  if v.origin.user then
    restore_target(v)
  elseif v.layout == "split" and state.win == v.win then
    local origin_win = v.origin.win
    state.win = nvim.nvim_win_is_valid(origin_win) and origin_win or nil
  end
  state.view = nil
end

---@return string
function M.view_statuscolumn()
  return view.statuscolumn(state.view and state.view.rows[vim.v.lnum], vim.v.virtnum)
end

local function check_row(row)
  if
    not nvim.nvim_buf_is_loaded(row.buf)
    or nvim.nvim_buf_get_lines(row.buf, row.lnum - 1, row.lnum, false)[1] ~= row.text
  then
    errors.raise("VIEW_STALE", "The source line changed. Reopen the view.")
  end
end

local function definition(row, col, symbol, deadline)
  local items, texts = nav.definition(row.buf, row.lnum, col, lsp_timeout(deadline))
  if #items == 0 then
    errors.raise("NO_DEFINITION", "No definition for " .. symbol)
  elseif #items > 1 then
    errors.raise(
      "AMBIGUOUS",
      "Multiple definitions for " .. symbol,
      { candidates = snippets(items, texts) }
    )
  end
  return items[1]
end

local function load_body(dest, row, col)
  local buf = prepare(dest.path, dest.line)
  if not buf then
    buf = vim.fn.bufadd(dest.path)
    local ok, err = with_swap_choice(vim.fn.bufload, buf)
    if not nvim.nvim_buf_is_loaded(buf) then
      if not ok then
        error(err, 0)
      end
      unreadable(dest.path)
    end
  end
  if vim.bo[buf].filetype == "" then
    local ft = vim.filetype.match({ buf = buf })
    if ft then
      vim.bo[buf].filetype = ft
    end
  end
  local first, last = nav.function_body(buf, dest.line, dest.col)
  if not first then
    errors.raise("NOT_EXPANDABLE", "Definition has no expandable function body")
  end
  return {
    buf = buf,
    path = dest.path,
    file = filename(buf),
    line = dest.line,
    col = dest.col,
    args = args.describe(row.buf, row.lnum, col, buf, dest.line, dest.col),
    start = first,
    total = nvim.nvim_buf_line_count(buf),
    count = last - first + 1,
  },
    nvim.nvim_buf_get_lines(buf, first - 1, last, true)
end

local function root(win, line, layout)
  local origin = window.capture(win)
  origin.previous_win = state.win
  local ranges = not line
      and state.current
      and state.current.buf == origin.buf
      and state.current.ranges
    or nil
  local base = line or (ranges and ranges[1].start) or origin.cursor[1]
  integer("line", base, nvim.nvim_buf_line_count(origin.buf))
  local col = base == origin.cursor[1] and origin.cursor[2] or 0
  local first, last = nav.function_range(origin.buf, base, col)
  local ok, name = pcall(nav.enclosing_function, origin.buf, base, col)
  origin.name = ok and name or nil
  local rows =
    view.rows(origin.buf, first, nvim.nvim_buf_get_lines(origin.buf, first - 1, last, true))
  return {
    origin = origin,
    win = win,
    layout = layout,
    rows = rows,
    expansions = {},
    next_id = 1,
  },
    ranges
end

local NON_FATAL_EXPAND = {
  NO_DEFINITION = true,
  AMBIGUOUS = true,
  NOT_EXPANDABLE = true,
  NO_LSP = true,
  VIEW_STALE = true,
  SYMBOL_NOT_FOUND = true,
  FILE_NOT_FOUND = true,
}

local function check_target(v, row, initial_view)
  -- During replacement the old view stays active while v describes the new source.
  local expected_view = initial_view or (v.buf and v or nil)
  local expected_buf = v.buf or v.origin.buf
  if
    current_view() ~= expected_view
    or (v.buf and not window.track(v))
    or not nvim.nvim_win_is_valid(v.win)
    or nvim.nvim_win_get_buf(v.win) ~= expected_buf
  then
    errors.raise("INTERNAL", "Target changed during definition lookup")
  end
  check_row(row)
end

local function row_indent(row)
  return nvim.nvim_buf_call(row.buf, function()
    return vim.fn.strdisplaywidth(row.text:match("^%s*"))
  end)
end

---@param value any
---@return { start: integer, end: integer }?
local function check_lines(value)
  value = optional(value)
  if value == nil then
    return nil
  end
  if type(value) ~= "table" then
    invalid("lines", "expected { start, end }, got " .. type(value))
  end
  local first, last = bounds("lines.", value, nil, false)
  return { start = first, ["end"] = last }
end

--- Narrow a loaded body to `range`, clamped to the body.
---@param exp table
---@param lines string[]
---@param range { start: integer, end: integer }
---@return string[]
local function narrow(exp, lines, range)
  local last = exp.start + exp.count - 1
  if range["end"] < exp.start or range.start > last then
    invalid("lines", ("expected a range overlapping the body %d-%d"):format(exp.start, last))
  end
  local first = math.max(range.start, exp.start)
  last = math.min(range["end"], last)
  local narrowed = vim.list_slice(lines, first - exp.start + 1, last - exp.start + 1)
  exp.start, exp.count = first, last - first + 1
  return narrowed
end

local function fold_lines()
  local cfg = require("explore_with_ai").config
  return cfg.view and cfg.view.fold_lines or 0
end

local function has_ancestor_def(v, path, dest_path, dest_line)
  local target_key = scope.resolve(dest_path) .. ":" .. dest_line
  for _, anc_id in ipairs(path) do
    local anc = v.expansions[anc_id]
    if anc and (scope.resolve(anc.path) .. ":" .. anc.line) == target_key then
      return true
    end
  end
  return false
end

local function close(v, replacing)
  if not window.track(v) then
    M.forget_view(v.buf)
    return
  end
  if window.can_close_split(v) then
    window.close_split(v, replacing)
    M.forget_view(v.buf)
    return
  end
  local origin = v.origin
  local buf = origin.buf
  check_pinned(v.win)
  if not nvim.nvim_buf_is_loaded(buf) then
    if origin.path == "" then
      unreadable(origin.path)
    end
    buf = prepare(origin.path) or vim.fn.bufadd(origin.path)
  else
    settle_disk_change(buf)
  end
  local win = window.track(v)
  if not win then
    errors.raise("NO_VIEW", "No expanded view is open")
  end
  window.leave(v, show_buffer, buf)
  M.forget_view(v.buf)
  window.restore(win, origin)
end

local function same_source(v, rows)
  local index = 0
  for _, row in ipairs(v.rows) do
    if view.id(row) == 0 then
      index = index + 1
      local current = rows[index]
      if
        not current
        or current.buf ~= row.buf
        or current.lnum ~= row.lnum
        or current.text ~= row.text
      then
        return false
      end
    end
  end
  return index == #rows
end

--- Only a user expanding from a source window can replace the active view.
local function expand(params, deadline, source_win, view_win)
  check_symbol("symbol", params.symbol)
  local occurrence = integer("occurrence", default(params.occurrence, 1))
  local line, id = optional(params.line), optional(params.id)
  if line ~= nil then
    integer("line", line)
  end
  local layout = default(params.layout, "replace")
  if layout ~= "replace" and layout ~= "split" then
    invalid("layout", 'expected "replace" or "split"')
  end
  local recursive = default(params.recursive, false)
  if type(recursive) ~= "boolean" then
    invalid("recursive", "expected a boolean, got " .. type(recursive))
  end
  local expand_scope = check_scope(params.scope, { "project", "all" }, "project")
  local max_depth = integer("max_depth", default(params.max_depth, 3))
  local range = check_lines(params.lines)
  if id ~= nil and id ~= 0 then
    integer("id", id)
    if not active_view().expansions[id] then
      invalid("id", "unknown expansion")
    end
  end
  local initial_view = current_view()
  local v, ranges = initial_view, nil
  if source_win then
    local candidate = root(source_win, line, layout)
    if not v or not same_source(v, candidate.rows) then
      v = candidate
      v.origin.user = true
      if initial_view then
        v.origin.previous_win = initial_view.origin.previous_win
      end
    end
  elseif not v then
    v, ranges = root(target(), line, layout)
    if layout == "replace" then
      check_pinned(v.win)
    end
  end
  if v.buf then
    v = active_view()
  end
  local index, col, found = view.find(v.rows, params.symbol, occurrence, line, id, ranges)
  if not index then
    errors.raise(
      "SYMBOL_NOT_FOUND",
      "Symbol not found: " .. params.symbol,
      { symbol = params.symbol, found = found }
    )
  end
  local row = v.rows[index]
  check_row(row)
  local changed = false
  local exp, first = view.existing(v, index, col)
  if not exp then
    local dest = definition(row, col, params.symbol, deadline)
    check_target(v, row, initial_view)
    local lines
    exp, lines = load_body(dest, row, col)
    check_target(v, row, initial_view)
    check_deadline(deadline)
    exp.symbol = params.symbol
    if range then
      lines = narrow(exp, lines, range)
    end
    v, first =
      view.insert(v, index, col, exp, lines, row_indent(row), not range and fold_lines() or 0)
    changed = true
  end

  if recursive and max_depth > 1 then
    local root_buf = nvim.nvim_buf_is_valid(v.origin.buf)
        and #vim.lsp.get_clients({ bufnr = v.origin.buf }) > 0
        and v.origin.buf
      or row.buf
    local proj_root = scope.project_root(root_buf)
    local cfg = require("explore_with_ai").config
    local exclude_dirs = cfg.view and cfg.view.exclude_dirs

    local function expand_children(parent_exp, depth)
      if depth >= max_depth then
        return
      end
      local calls =
        view.calls(parent_exp.buf, parent_exp.start, parent_exp.start + parent_exp.count - 1)
      for _, call in ipairs(calls) do
        local call_idx = view.row_index(v, parent_exp.id, call.lnum)
        if call_idx then
          local call_row = v.rows[call_idx]
          local child_exp = view.existing(v, call_idx, call.col)
          if child_exp then
            if
              (
                expand_scope ~= "project"
                or scope.is_in_project(child_exp.path, proj_root, exclude_dirs)
              )
              and not has_ancestor_def(v, call_row.path, child_exp.path, child_exp.line)
            then
              expand_children(child_exp, depth + 1)
            end
          else
            check_deadline(deadline)
            local ok, res, child_lines = pcall(function()
              check_row(call_row)
              local dest = definition(call_row, call.col, call.symbol, deadline)
              check_target(v, call_row, initial_view)
              if
                expand_scope == "project"
                and not scope.is_in_project(dest.path, proj_root, exclude_dirs)
              then
                return nil
              end
              if has_ancestor_def(v, call_row.path, dest.path, dest.line) then
                return nil
              end
              local loaded_exp, loaded_lines = load_body(dest, call_row, call.col)
              check_target(v, call_row, initial_view)
              check_deadline(deadline)
              return loaded_exp, loaded_lines
            end)
            if not ok then
              if not (type(res) == "table" and NON_FATAL_EXPAND[res.code]) then
                error(res, 0)
              end
            elseif res and child_lines then
              res.symbol = call.symbol
              v = view.insert(
                v,
                call_idx,
                call.col,
                res,
                child_lines,
                row_indent(call_row),
                fold_lines()
              )
              changed = true
              expand_children(res, depth + 1)
            end
          end
        end
      end
    end

    expand_children(exp, 1)
  end

  if changed then
    if v.buf then
      view.draw(v)
    else
      window.create(v, show_buffer)
      if initial_view then
        local ok, err = pcall(close, initial_view, true)
        if not ok and nvim.nvim_buf_is_valid(initial_view.buf) then
          window.close_split(v, true)
          nvim.nvim_set_current_win(source_win)
          window.restore(source_win, v.origin)
          error(err, 0)
        end
      end
    end
    state.view = v
  end
  if changed or source_win then
    state.win = v.win
  end
  if source_win and v.win ~= nvim.nvim_get_current_win() then
    nvim.nvim_set_current_win(v.win)
  end
  view.reveal(v, index, first, view.subtree_count(v, first, exp.id), view_win)
  vim.cmd.redraw()
  return view.result(v, exp)
end

---@param params table
---@param deadline? number Monotonic time in nanoseconds.
---@return table
function M.expand(params, deadline)
  return expand(params, deadline)
end

--- User commands and local view mappings only. Never registered with RPC.
---@param recursive? boolean
function M.expand_at_cursor(recursive)
  local win = nvim.nvim_get_current_win()
  if nvim.nvim_win_get_config(win).relative ~= "" then
    errors.raise("INVALID_ARGS", "Cannot expand in a floating window")
  end
  local cursor = nvim.nvim_win_get_cursor(win)
  local v = current_view()
  local row = v and v.buf == nvim.nvim_get_current_buf() and v.rows[cursor[1]]
  if v and row and row.folded then
    local next_view = view.unfold(v, cursor[1])
    view.draw(next_view)
    state.view = next_view
    nvim.nvim_win_set_cursor(win, { cursor[1], 0 })
    vim.cmd.redraw()
    return
  end
  local ok, word = pcall(vim.fn.expand, "<cword>")
  local occurrence = ok and view.occurrence(nvim.nvim_get_current_line(), word, cursor[2])
  if not occurrence then
    errors.raise("SYMBOL_NOT_FOUND", "No word under the cursor")
  end
  local params = {
    symbol = word,
    line = row and row.lnum or cursor[1],
    id = row and view.id(row) or 0,
    occurrence = occurrence,
    recursive = recursive,
    layout = "split",
  }
  expand(params, nil, not row and win or nil, row and win or nil)
end

local function collapse(v, id, win)
  id = integer("id", id)
  local exp = v.expansions[id]
  if not exp then
    invalid("id", "unknown expansion")
  end
  local next_view, closed, index = view.collapse(v, id)
  view.draw(next_view)
  state.view = next_view
  move(win, index, exp.call.col)
  return { closed = closed, expansions = vim.tbl_count(next_view.expansions) }
end

---@param params table
---@return table
function M.collapse(params)
  local v = active_view()
  return collapse(v, params.id, v.win)
end

function M.collapse_at_cursor()
  local v = active_view()
  collapse(v, view.id(v.rows[vim.fn.line(".")]), nvim.nvim_get_current_win())
end

---@return string
function M.source_at_cursor()
  local v = active_view()
  local row = v.rows[vim.fn.line(".")]
  return ("%s:%d (depth %d)"):format(source_file(v, row), row.lnum, #row.path)
end

---@param params table
---@return table
function M.view_rows(params)
  local v = active_view()
  return view.page(v, display(v.origin.path), integer("start", default(params.start, 1), #v.rows))
end

---@return table
function M.close_view()
  close(active_view())
  vim.cmd.redraw()
  return M.get_location({})
end

-- Use a local window choice for mappings without redirecting subsequent RPCs.
local function at_cursor(v)
  return vim.tbl_extend("force", v, { win = nvim.nvim_get_current_win() })
end

function M.close_at_cursor()
  close(at_cursor(active_view()))
  vim.cmd.redraw()
end

--- Resolve before leaving so an ambiguous jump keeps the view intact.
function M.jump_from_view()
  local initial = active_view()
  local v = at_cursor(initial)
  local cursor = nvim.nvim_win_get_cursor(v.win)
  local row = v.rows[cursor[1]]
  check_row(row)
  local word = nvim.nvim_win_call(v.win, function()
    return vim.fn.expand("<cword>")
  end)
  local dest = definition(row, cursor[2], word)
  check_target(v, row, initial)
  local dest_win = window.jump_target(v)
  check_pinned(dest_win, nav.loaded_buffer(dest.path))
  local buf = prepare(dest.path, dest.line) or vim.fn.bufadd(dest.path)
  check_target(v, row, initial)
  local current_target = window.jump_target(v)
  if dest_win ~= current_target then
    dest_win = current_target
    check_pinned(dest_win, buf)
  end
  window.leave(v, show_buffer, buf, dest_win)
  M.forget_view(v.buf)
  vim.bo[buf].buflisted = true
  local line = math.min(dest.line, nvim.nvim_buf_line_count(buf))
  apply(dest_win, { { start = line } })
  move(dest_win, line, dest.col)
  if v.origin.user then
    restore_target(v)
  end
end

return M

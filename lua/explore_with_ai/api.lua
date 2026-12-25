---@class explore_with_ai.api
local M = {}

local nvim = vim.api
local annot = require("explore_with_ai.core.annot")
local errors = require("explore_with_ai.errors")
local nav = require("explore_with_ai.core.nav")
local state = require("explore_with_ai.state")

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

-- Commit the choice only after the operation succeeds.
local function target()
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

-- Neovim keeps surrogates and a partial final character in UTF-8 files.
-- Both need replacing before the text crosses RPC.
local function utf8_sequence(text, i)
  local lead, second = text:byte(i, i + 1)
  if lead < 0xC2 or lead > 0xF4 then
    return i, false
  end
  local last = i + (lead < 0xE0 and 1 or lead < 0xF0 and 2 or 3)
  for j = i + 1, last do
    local byte = text:byte(j)
    if not byte then
      return #text, false, true
    end
    if byte < 0x80 or byte > 0xBF then
      return j - 1, false
    end
  end
  if lead == 0xED and second >= 0xA0 then
    return last, false, true
  end
  local invalid = (lead == 0xE0 and second < 0xA0)
    or (lead == 0xF0 and second < 0x90)
    or (lead == 0xF4 and second >= 0x90)
  return last, not invalid
end

local function utf8_text(text, detecting)
  local i = text:find("[\128-\255]")
  local parts, start = {}, 1
  while i do
    local last, valid, tolerated = utf8_sequence(text, i)
    if not valid then
      if detecting and not tolerated then
        return nil
      end
      -- On reading, Neovim turns each byte of a cut-off last character into "?".
      local surrogate = text:byte(i) == 0xED and last == i + 2
      local cut_off = detecting and last == #text and not surrogate
      parts[#parts + 1] = text:sub(start, i - 1) .. (cut_off and ("?"):rep(last - i + 1) or "�")
      start = last + 1
    end
    i = text:find("[\128-\255]", last + 1)
  end
  if start == 1 then
    return text
  end
  parts[#parts + 1] = text:sub(start)
  return table.concat(parts)
end

local function position(win)
  local buf = nvim.nvim_win_get_buf(win)
  local cursor = nvim.nvim_win_get_cursor(win)
  local symbol = nav.enclosing_function(buf, cursor[1], cursor[2])
  return {
    file = filename(buf),
    line = cursor[1],
    col = cursor[2] + 1,
    symbol = symbol and utf8_text(symbol),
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

---@param params table
---@return table
function M.get_location(params)
  local win = target()
  local result = position(win)
  result.word = nvim.nvim_win_call(win, function()
    -- expand() raises E348 on an empty line.
    local ok, word = pcall(vim.fn.expand, "<cword>")
    if ok and word ~= "" then
      return utf8_text(word)
    end
  end)
  result.focus = current_focus()
  result.annotations = #annotation_ids()
  result.depth = 0
  state.win = win
  return result
end

local function check_file(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" or vim.fn.filereadable(path) == 0 then
    errors.raise("FILE_NOT_FOUND", "Cannot read " .. path, { file = display(path) })
  end
end

local boms = {
  { "\255\254\0\0", "utf-32le" },
  { "\0\0\254\255", "utf-32be" },
  { "\239\187\191", "utf-8" },
  { "\255\254", "utf-16le" },
  { "\254\255", "utf-16be" },
}

local function convert(bytes, encoding)
  if encoding == "default" then
    local locale = vim.v.ctype
    encoding = locale:match("%.([^@]+)")
      or ((locale == "C" or locale == "POSIX") and "ascii" or "utf-8")
  end
  local name = encoding:lower():gsub("^utf(%d)", "utf-%1")
  if name == "utf-16" or name == "utf-32" then
    name = name .. "be"
  end
  for _, bom in ipairs(boms) do
    if (name == "ucs-bom" or name == bom[2]) and vim.startswith(bytes, bom[1]) then
      bytes, name = bytes:sub(#bom[1] + 1), bom[2]
      break
    end
  end
  if name == "ucs-bom" then
    return nil
  end
  if name == "utf-8" then
    return utf8_text(bytes, true)
  end
  local text = vim.iconv(bytes, name, "utf-8")
  if not text then
    return nil
  end
  -- iconv() puts a question mark in place of what it cannot convert. Converting
  -- back is no test: CP932 has several byte sequences for one character.
  local _, before = bytes:gsub("%?", "")
  local _, after = text:gsub("%?", "")
  if after <= before then
    return utf8_text(text, true)
  end
end

local function decode(bytes)
  local encodings = vim.opt.fileencodings:get()
  if #encodings == 0 then
    encodings = { vim.go.fileencoding ~= "" and vim.go.fileencoding or "utf-8" }
  end
  for _, encoding in ipairs(encodings) do
    local text = convert(bytes, encoding)
    if text then
      return text
    end
  end
  return vim.iconv(bytes, "latin1", "utf-8")
end

local function read_file(path)
  check_file(path)
  -- Decode before splitting: a newline can span multiple bytes.
  local file = io.open(path, "rb")
  local bytes = file and file:read("*a")
  if file then
    file:close()
  end
  if not bytes then
    errors.raise("FILE_NOT_FOUND", "Cannot read " .. path, { file = display(path) })
  end
  local text = decode(bytes)
  local lines = vim.split(text:gsub("\n$", ""), "\n", { plain = true })
  -- As Neovim does, take CRLF for the line ending only when every line has it.
  local ends_with_newline = text:sub(-1) == "\n"
  for i, line in ipairs(lines) do
    if line:sub(-1) ~= "\r" and (i < #lines or ends_with_newline) then
      return lines
    end
  end
  for i, line in ipairs(lines) do
    if i < #lines or ends_with_newline then
      lines[i] = line:gsub("\r$", "")
    end
  end
  return lines
end

-- Neovim knows a file by its inode, so this also finds it under another name (a
-- symlink or a hard link). Not bufnr(): it matches names as patterns.
local function loaded_buffer(path)
  if vim.fn.bufloaded(path) == 1 then
    return vim.fn.bufadd(path) -- returns the existing buffer
  end
end

local function read_source(win, file)
  if file == nil then
    return nvim.nvim_win_get_buf(win)
  end
  local path = absolute(file)
  local buf = loaded_buffer(path)
  if buf then
    return buf
  end
  return nil, read_file(path), path
end

---@param params table
---@return table
function M.read_range(params)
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
      result.lines[i] = utf8_text(line)
    end
  end
  state.win = win
  return result
end

local function validate_range(range, arg, total)
  if type(range) ~= "table" then
    invalid(arg, "expected a range")
  end
  local first, last = bounds(arg .. ".", range, total, true)
  local symbol = optional(range.symbol)
  local occurrence = optional(range.occurrence)
  if symbol ~= nil and (type(symbol) ~= "string" or symbol == "" or symbol:find("[\r\n]")) then
    invalid(arg .. ".symbol", "expected a non-empty single-line string")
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

-- Shows `buf` in the current window, loading it there if needed: a user's
-- FileType and BufReadPost autocmds set window options and restore the cursor,
-- which would be lost if the file were loaded anywhere else.
local function show_buffer(buf)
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
  -- :buffer records the jump. :hide preserves edits even with 'nohidden'.
  local ok, err = pcall(vim.cmd, "silent hide buffer " .. buf)
  nvim.nvim_del_autocmd(id)
  if protect and nvim.nvim_buf_is_valid(old) then
    vim.bo[old].bufhidden = hidden
  end
  -- A user's autocmd can raise after the buffer is shown, so judge by the outcome.
  if nvim.nvim_get_current_buf() ~= buf or not nvim.nvim_buf_is_loaded(buf) then
    error(ok and "Neovim did not show buffer " .. buf or err, 0)
  end
end

---@param params table
---@return table
function M.open(params)
  local path = absolute(params.file)
  local line = optional(params.line)
  if line ~= nil then
    integer("line", line)
  end
  local win = target()
  local buf = loaded_buffer(path)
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
  local total
  if buf then
    settle_disk_change(buf)
    total = nvim.nvim_buf_line_count(buf)
  else
    total = #read_file(path)
  end
  if line then
    integer("line", line, total)
  end
  buf = buf or vim.fn.bufadd(path)
  nvim.nvim_win_call(win, function()
    show_buffer(buf)
  end)
  vim.bo[buf].buflisted = true
  if line then
    -- Autocmds may have changed the text while the file was loading.
    line = math.min(line, nvim.nvim_buf_line_count(buf))
    -- Focus first: moving the cursor would scroll the line to the window's edge,
    -- and the focus leaves a visible line where it is.
    apply(win, { { start = line } })
    local text = nvim.nvim_buf_get_lines(buf, line - 1, line, true)[1]
    nvim.nvim_win_set_cursor(win, { line, (text:find("%S") or 1) - 1 })
    vim.cmd.redraw()
  else
    clear(win)
  end
  return position(win)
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

local function check_text(text)
  if type(text) ~= "string" or not text:find("%S") or text:find("%z") then
    invalid("text", "expected text that is not blank")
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
  local line = integer("line", params.line)
  local text = check_text(params.text)
  local above_or_below = default(params.position, "above")
  if above_or_below ~= "above" and above_or_below ~= "below" then
    invalid("position", 'expected "above" or "below"')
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
  state.annotations[id] =
    { buf = buf, extmark_id = annot.track(buf, line), text = text, position = above_or_below }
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
  item.text = check_text(params.text)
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

local function check_scope(scope, allowed)
  scope = default(scope, "all")
  if not vim.list_contains(allowed, scope) then
    invalid("scope", "expected one of " .. table.concat(allowed, ", "))
  end
  return scope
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

return M

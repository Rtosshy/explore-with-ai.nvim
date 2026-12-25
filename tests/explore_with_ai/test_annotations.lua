-- Tests for the annotation methods of lua/explore_with_ai/api.lua.

local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.o.lines, child.o.columns = 20, 60
      child.o.winborder = "rounded"
      child.lua([[
        require("explore_with_ai").setup()
        api = require("explore_with_ai.api")
        rpc = require("explore_with_ai.rpc")
        state = require("explore_with_ai.state")
        annot = require("explore_with_ai.core.annot")
        a = vim.api
        a.nvim_buf_set_lines(0, 0, -1, false, { "one", "  two", "three", "four" })
        vim.bo.modified = false
        function call(method, params)
          local res = rpc.dispatch(method, params or {})
          return res.ok and res.result or res.error
        end
        function snapshot()
          return {
            view = vim.fn.winsaveview(),
            state = vim.deepcopy(state),
            marks = a.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }),
          }
        end
      ]])
    end,
    post_once = child.stop,
  },
})

--- The text on screen, top to bottom, without trailing blanks and filler rows.
local function screen()
  -- The first redraw notices the change, and the new drawing is scheduled.
  child.cmd("redraw")
  child.cmd("redraw")
  local rows = {}
  for _, cells in ipairs(child.get_screenshot().text) do
    local row = table.concat(cells):gsub("%s+$", "")
    if row == "~" then
      break
    end
    rows[#rows + 1] = row
  end
  return rows
end

local function call(method, params)
  return child.lua_get("call(...)", { method, params or vim.empty_dict() })
end

T["annotate shows the text above the line with its indent"] = function()
  eq(call("annotate", { line = 2, text = "note" }), {
    id = 1,
    file = "",
    line = 2,
    position = "above",
  })
  eq(screen(), {
    "one",
    "  ╭─ AI 1 ─╮",
    "  │ note   │",
    "  ╰────────╯",
    "  two",
    "three",
    "four",
  })
end

T["annotate shows the text below the line"] = function()
  call("annotate", { line = 2, text = "note", position = "below" })
  eq(screen(), {
    "one",
    "  two",
    "  ╭─ AI 1 ─╮",
    "  │ note   │",
    "  ╰────────╯",
    "three",
    "four",
  })
end

T["eol notes share a mark and coexist with an above annotation"] = function()
  call("annotate", { line = 2, position = "eol", text = "first" })
  call("annotate", { line = 2, text = "above" })
  call("annotate", { line = 2, position = "eol", text = "last" })
  eq(screen(), {
    "one",
    "  ╭─ AI 2 ─╮",
    "  │ above  │",
    "  ╰────────╯",
    "  two  AI 1: first  AI 3: last",
    "three",
    "four",
  })
  eq(child.lua_get("#a.nvim_buf_get_extmarks(0, annot.ns_view, 0, -1, {})"), 2)
end

T["all notes fall back above line 1 in ID order and return after widening"] = function()
  local code = ("x"):rep(44)
  child.api.nvim_buf_set_lines(0, 0, 1, false, { code })
  call("annotate", { line = 1, position = "eol", text = "first" })
  call("annotate", { line = 1, text = "middle" })
  call("annotate", { line = 1, position = "eol", text = "last" })
  eq(screen(), {
    "╭─ AI 1 ─╮",
    "│ first  │",
    "╰────────╯",
    "╭─ AI 2 ─╮",
    "│ middle │",
    "╰────────╯",
    "╭─ AI 3 ─╮",
    "│ last   │",
    "╰────────╯",
    code,
    "  two",
    "three",
    "four",
  })
  eq(call("list_annotations").annotations[1].position, "eol")
  child.o.columns = 80
  eq(screen(), {
    "╭─ AI 2 ─╮",
    "│ middle │",
    "╰────────╯",
    code .. "  AI 1: first  AI 3: last",
    "  two",
    "three",
    "four",
  })
end

T["inline virtual text counts toward the line width"] = function()
  child.lua([[
    a.nvim_buf_set_extmark(0, a.nvim_create_namespace("hint"), 0, 0, {
      virt_text = { { ("x"):rep(50) } },
      virt_text_pos = "inline",
    })
  ]])
  call("annotate", { line = 1, position = "eol", text = "a\tb" })
  eq(vim.list_slice(screen(), 1, 2), { "╭─ AI 1 ─╮", "│ a b    │" })
  eq(call("list_annotations").annotations[1].text, "a\tb")
end

T["wrap uses the last screen row"] = function()
  child.wo.wrap = true
  child.api.nvim_buf_set_lines(0, 0, 1, false, { ("x"):rep(65) })
  call("annotate", { line = 1, position = "eol", text = "note" })
  eq(screen()[2], "xxxxx  AI 1: note")
end

T["nowrap leaves no room beyond the right edge"] = function()
  child.wo.wrap = false
  child.api.nvim_buf_set_lines(0, 0, 1, false, { ("x"):rep(65) })
  call("annotate", { line = 1, position = "eol", text = "note" })
  eq(
    vim.list_slice(screen(), 1, 3),
    { "╭─ AI 1 ─╮", "│ note   │", "╰────────╯" }
  )
end

T["a wrapped line that exactly fills the row shows the note above"] = function()
  child.wo.wrap = true
  child.api.nvim_buf_set_lines(0, 0, 1, false, { ("x"):rep(60) })
  call("annotate", { line = 1, position = "eol", text = "note" })
  eq(
    vim.list_slice(screen(), 1, 3),
    { "╭─ AI 1 ─╮", "│ note   │", "╰────────╯" }
  )
end

T["the gap after the code counts against the room for a note"] = function()
  local code = ("x"):rep(39)
  child.api.nvim_buf_set_lines(0, 0, 1, false, { code })
  call("annotate", { line = 1, position = "eol", text = ("y"):rep(30) })
  eq(screen()[1], code .. "  AI 1: " .. ("y"):rep(12) .. "…")
end

for name, newline in pairs({ CR = "\r", LF = "\n", CRLF = "\r\n" }) do
  T["eol rejects " .. name .. " before adding or updating"] = function()
    call("annotate", { line = 1, position = "eol", text = "original" })
    child.lua("before = snapshot()")
    local text = "a" .. newline .. "b"
    for method, params in pairs({
      annotate = { line = 2, position = "eol", text = text, focus = { ranges = { { start = 2 } } } },
      update_annotation = { id = 1, text = text },
    }) do
      local err = call(method, params)
      eq({ err.code, err.data.arg }, { "INVALID_ARGS", "text" })
      eq(child.lua_get("vim.deep_equal(snapshot(), before)"), true)
    end
  end
end

T["eol notes can be hidden, updated, listed and removed without edits"] = function()
  child.lua("seq = vim.fn.undotree().seq_last")
  eq(call("annotate", { line = 1, position = "eol", text = "old" }).position, "eol")
  eq(screen(), { "one  AI 1: old", "  two", "three", "four" })
  child.lua("api.toggle_annotations()")
  eq(call("update_annotation", { id = 1, text = "new" }).hidden, true)
  eq(screen()[1], "one")
  eq(call("list_annotations"), {
    hidden = true,
    annotations = { { id = 1, file = "", line = 1, position = "eol", text = "new" } },
  })
  child.lua("api.toggle_annotations()")
  eq(screen()[1], "one  AI 1: new")
  call("remove_annotation", { id = 1 })
  eq(screen()[1], "one")
  eq(child.bo.modified, false)
  eq(child.lua_get("vim.fn.undotree().seq_last == seq"), true)
end

T["an annotation above line 1 is visible"] = function()
  call("annotate", { line = 1, text = "a\nb" })
  eq(screen(), {
    "╭─ AI 1 ─╮",
    "│ a      │",
    "│ b      │",
    "╰────────╯",
    "one",
    "  two",
    "three",
    "four",
  })
end

T["removing the annotation above line 1 leaves no gap"] = function()
  call("annotate", { line = 1, text = "a\nb" })
  call("remove_annotation", { id = 1 })
  eq(screen(), { "one", "  two", "three", "four" })
end

T["annotations on one line appear in the order they were added"] = function()
  child.o.lines = 48
  for i = 1, 6 do
    call("annotate", { line = 3, text = "above " .. i })
    call("annotate", { line = 2, text = "below " .. i, position = "below" })
  end
  local rows, order = screen(), {}
  for _, row in ipairs(rows) do
    order[#order + 1] = row:match("above %d") or row:match("below %d")
  end
  eq(#order, 12)
  local above, below = {}, {}
  for _, text in ipairs(order) do
    table.insert(text:find("above") and above or below, tonumber(text:match("%d")))
  end
  eq(above, { 1, 2, 3, 4, 5, 6 })
  eq(below, { 1, 2, 3, 4, 5, 6 })
end

T["changing winborder redraws existing annotations"] = function()
  call("annotate", { line = 2, text = "note" })
  eq(screen()[2], "  ╭─ AI 1 ─╮")
  child.o.winborder = "double"
  eq(screen()[2], "  ╔═ AI 1 ═╗")
end

T["a change in float background redraws a borderless annotation"] = function()
  child.o.winborder = "none"
  child.lua([[
    a.nvim_set_hl(0, "Normal", { bg = "#101010" })
    a.nvim_set_hl(0, "NormalFloat", { bg = "#202020" })
  ]])
  call("annotate", { line = 2, text = "note" })
  eq(screen()[2], "   AI 1")
  child.lua([[a.nvim_set_hl(0, "NormalFloat", { link = "Normal" })]])
  eq(screen()[2], "  ╭─ AI 1 ─╮")
end

T["annotate leaves the text, 'modified' and the undo history alone"] = function()
  child.lua("seq = vim.fn.undotree().seq_last")
  call("annotate", { line = 1, text = "note" })
  child.o.winborder = "single"
  eq(screen()[1], "┌─ AI 1 ─┐")
  call("update_annotation", { id = 1, text = "other" })
  call("remove_annotation", { id = 1 })
  eq(child.api.nvim_buf_get_lines(0, 0, -1, true), { "one", "  two", "three", "four" })
  eq(child.bo.modified, false)
  eq(child.lua_get("vim.fn.undotree().seq_last == seq"), true)
end

T["annotate without focus does not scroll or move the cursor"] = function()
  child.lua([[
    a.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "x" }, 100))
    a.nvim_win_set_cursor(0, { 50, 0 })
    view = vim.fn.winsaveview()
  ]])
  call("annotate", { line = 90, text = "note" })
  eq(child.lua_get("vim.deep_equal(vim.fn.winsaveview(), view)"), true)
end

T["annotate with focus brings the annotation into view too"] = function()
  child.lua([[a.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "x" }, 100))]])
  call("annotate", { line = 60, text = "a\nb\nc\nd", focus = { ranges = { { start = 60 } } } })
  local rows = screen()
  eq(vim.tbl_contains(rows, "│ a      │") and vim.tbl_contains(rows, "│ d      │"), true)
  eq(call("get_location").focus.ranges, { { start = 60, ["end"] = 60 } })
end

for name, params in pairs({
  ["line past the end"] = { line = 5, text = "x" },
  ["blank text"] = { line = 1, text = " \n" },
  ["NUL in text"] = { line = 1, text = "a\0b" },
  ["missing text"] = { line = 1 },
  ["unknown position"] = { line = 1, text = "x", position = "left" },
  ["false as position"] = { line = 1, text = "x", position = false },
  ["focus that is not an object"] = { line = 1, text = "x", focus = "a" },
  ["focus without ranges"] = { line = 1, text = "x", focus = { a = 1 } },
  ["focus past the end"] = { line = 1, text = "x", focus = { ranges = { { start = 9 } } } },
  ["focus on a missing symbol"] = {
    line = 1,
    text = "x",
    focus = { ranges = { { start = 1, symbol = "zzz" } } },
  },
}) do
  T["annotate changes nothing with " .. name] = function()
    call("annotate", { line = 1, text = "first", focus = { ranges = { { start = 1 } } } })
    child.lua("before = snapshot()")
    local code = name:find("symbol") and "SYMBOL_NOT_FOUND" or "INVALID_ARGS"
    eq(call("annotate", params).code, code)
    eq(child.lua_get("vim.deep_equal(snapshot(), before)"), true)
  end
end

T["an argument of focus is named by its path"] = function()
  local err = call("annotate", { line = 1, text = "x", focus = { ranges = { { start = 9 } } } })
  eq(err.data, { arg = "focus.ranges[1].start" })
end

T["annotate treats vim.NIL as omitted"] = function()
  child.lua(
    [[result = call("annotate", { line = 1, text = "x", position = vim.NIL, focus = vim.NIL })]]
  )
  eq(child.lua_get("result.position"), "above")
end

T["annotate opens the fold that hides the line"] = function()
  child.cmd("2,3fold")
  call("annotate", { line = 3, text = "note" })
  eq(screen(), {
    "one",
    "  two",
    "╭─ AI 1 ─╮",
    "│ note   │",
    "╰────────╯",
    "three",
    "four",
  })
end

T["the list reports where the lines are now"] = function()
  call("annotate", { line = 3, text = "note" })
  child.api.nvim_buf_set_lines(0, 0, 0, false, { "new", "new" })
  eq(call("list_annotations"), {
    annotations = { { id = 1, file = "", line = 5, position = "above", text = "note" } },
    hidden = false,
  })
  eq(screen(), {
    "new",
    "new",
    "one",
    "  two",
    "╭─ AI 1 ─╮",
    "│ note   │",
    "╰────────╯",
    "three",
    "four",
  })
end

T["an annotation survives the deletion of its line"] = function()
  call("annotate", { line = 2, text = "note" })
  child.api.nvim_buf_set_lines(0, 1, 2, false, {})
  eq(call("list_annotations").annotations[1].line, 2)
end

T["update replaces the text and keeps the order"] = function()
  call("annotate", { line = 2, text = "a" })
  call("annotate", { line = 2, text = "b" })
  eq(call("update_annotation", { id = 1, text = "A" }).id, 1)
  eq(screen(), {
    "one",
    "  ╭─ AI 1 ─╮",
    "  │ A      │",
    "  ╰────────╯",
    "  ╭─ AI 2 ─╮",
    "  │ b      │",
    "  ╰────────╯",
    "  two",
    "three",
    "four",
  })
end

T["update keeps the old text when the new one is blank"] = function()
  call("annotate", { line = 2, text = "a" })
  eq(call("update_annotation", { id = 1, text = "" }).data, { arg = "text" })
  eq(call("list_annotations").annotations[1].text, "a")
end

T["remove takes away one annotation, and its id is not used again"] = function()
  call("annotate", { line = 2, text = "a" })
  call("annotate", { line = 2, text = "b" })
  eq(call("remove_annotation", { id = 2 }), { removed = 1 })
  eq(screen(), {
    "one",
    "  ╭─ AI 1 ─╮",
    "  │ a      │",
    "  ╰────────╯",
    "  two",
    "three",
    "four",
  })
  eq(call("annotate", { line = 2, text = "c" }).id, 3)
end

for _, method in ipairs({ "update_annotation", "remove_annotation" }) do
  T[method .. " rejects an unknown id"] = function()
    local err = call(method, { id = 7, text = "x" })
    eq({ err.code, err.data }, { "INVALID_ARGS", { arg = "id" } })
  end
end

T["clear_annotations can keep other buffers"] = function()
  call("annotate", { line = 1, text = "first" })
  child.cmd("hide enew")
  call("annotate", { line = 1, text = "second" })
  eq(call("clear_annotations", { scope = "buffer" }), { removed = 1 })
  eq(call("list_annotations").annotations[1].text, "first")
  eq(call("clear_annotations"), { removed = 1 })
end

for scope, expected in pairs({ focus = { 1, false }, annotations = { 0, true }, all = { 0, false } }) do
  T["clear removes " .. scope] = function()
    call("annotate", { line = 1, text = "x", focus = { ranges = { { start = 1 } } } })
    call("clear", { scope = scope })
    local loc = call("get_location")
    eq({ loc.annotations, loc.focus ~= nil }, expected)
  end
end

T["clear rejects an unknown scope and does not choose a window"] = function()
  eq(call("clear", { scope = "window" }).data, { arg = "scope" })
  call("clear")
  eq(child.lua_get("state.win == nil"), true)
end

T["long text wraps again when the window changes its width"] = function()
  local text = ("日本語"):rep(15)
  call("annotate", { line = 2, text = text })
  local wide = #screen()
  child.cmd("rightbelow vnew")
  child.cmd("redraw")
  child.lua([[
    width = a.nvim_win_get_width(state.win)
    marks = a.nvim_buf_get_extmarks(a.nvim_win_get_buf(state.win), annot.ns_view, 0, -1, { details = true })
    widths = vim.tbl_map(function(chunks)
      return vim.fn.strdisplaywidth(table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks)))
    end, marks[1][4].virt_lines)
  ]])
  local widths, width = child.lua_get("widths"), child.lua_get("width")
  eq(#widths > wide - 4, true)
  for _, w in ipairs(widths) do
    eq(w <= width, true)
  end
end

T["the width leaves out the number column"] = function()
  child.wo.number = true
  call("annotate", { line = 1, text = ("x"):rep(60) })
  eq(screen()[2], "    │ " .. ("x"):rep(52) .. " │")
end

T["a buffer that comes back into a window shows its annotations"] = function()
  call("annotate", { line = 2, text = "note" })
  child.cmd("hide enew")
  call("update_annotation", { id = 1, text = "changed" })
  child.cmd("buffer #")
  eq(screen(), {
    "one",
    "  ╭─ AI 1 ──╮",
    "  │ changed │",
    "  ╰─────────╯",
    "  two",
    "three",
    "four",
  })
end

T["hidden annotations come back, on their current lines"] = function()
  call("annotate", { line = 2, text = "note" })
  child.lua("api.toggle_annotations()")
  child.api.nvim_buf_set_lines(0, 0, 0, false, { "new" })
  eq(screen(), { "new", "one", "  two", "three", "four" })
  child.lua("api.toggle_annotations()")
  eq(screen(), {
    "new",
    "one",
    "  ╭─ AI 1 ─╮",
    "  │ note   │",
    "  ╰────────╯",
    "  two",
    "three",
    "four",
  })
end

T["annotations added while hidden stay hidden and say so"] = function()
  child.lua("api.toggle_annotations()")
  eq(call("annotate", { line = 2, text = "note" }).hidden, true)
  eq(call("list_annotations").hidden, true)
  child.cmd("vnew | close")
  eq(screen(), { "one", "  two", "three", "four" })
  child.lua("api.toggle_annotations()")
  eq(#screen(), 7)
end

for _, command in ipairs({ "bunload!", "bwipeout!" }) do
  T["annotations disappear with :" .. command] = function()
    child.lua([[
      path = vim.fn.tempname()
      vim.fn.writefile({ "a", "b" }, path)
      vim.cmd("edit! " .. path)
    ]])
    call("annotate", { line = 1, text = "old" })
    child.cmd(command)
    eq(call("list_annotations").annotations, {})
    eq(call("update_annotation", { id = 1, text = "x" }).code, "INVALID_ARGS")
    eq(call("annotate", { line = 1, text = "new" }).id, 2)
    eq(#call("list_annotations").annotations, 1)
    eq(child.cmd_capture("messages"):find("explore%-with%-ai"), nil)
  end
end

T["annotations stay on their line when a shorter file is read again"] = function()
  child.lua([[
    path = vim.fn.tempname()
    vim.fn.writefile({ "a", "b", "c" }, path)
    vim.cmd("edit! " .. path)
  ]])
  call("annotate", { line = 2, text = "second" })
  call("annotate", { line = 3, text = "third" })
  child.lua([[vim.fn.writefile({ "a", "b" }, path)]])
  child.cmd("edit!")
  eq(screen(), {
    "a",
    "╭─ AI 1 ─╮",
    "│ second │",
    "╰────────╯",
    "╭─ AI 2 ─╮",
    "│ third  │",
    "╰────────╯",
    "b",
  })
end

T["annotations that meet on one line keep the order they were added in"] = function()
  call("annotate", { line = 3, text = "first" })
  call("annotate", { line = 2, text = "second" })
  child.api.nvim_buf_set_lines(0, 1, 2, false, {})
  eq(screen(), {
    "one",
    "╭─ AI 1 ─╮",
    "│ first  │",
    "╰────────╯",
    "╭─ AI 2 ─╮",
    "│ second │",
    "╰────────╯",
    "three",
    "four",
  })
  child.cmd("undo")
  eq(screen(), {
    "one",
    "  ╭─ AI 2 ─╮",
    "  │ second │",
    "  ╰────────╯",
    "  two",
    "╭─ AI 1 ─╮",
    "│ first  │",
    "╰────────╯",
    "three",
    "four",
  })
end

T["an annotation below a deleted last line stays visible"] = function()
  call("annotate", { line = 4, text = "note", position = "below" })
  child.api.nvim_buf_set_lines(0, 3, 4, false, {})
  eq(screen(), {
    "one",
    "  two",
    "three",
    "╭─ AI 1 ─╮",
    "│ note   │",
    "╰────────╯",
  })
end

T["the text wraps again when a sign column appears"] = function()
  child.o.signcolumn = "auto"
  call("annotate", { line = 2, text = ("x"):rep(54) })
  eq(#screen(), 7)
  child.lua([[
    a.nvim_buf_set_extmark(0, a.nvim_create_namespace("sign"), 0, 0, { sign_text = "E" })
  ]])
  eq(screen(), {
    "E one",
    "    ╭─ AI 1 " .. ("─"):rep(47) .. "╮",
    "    │ " .. ("x"):rep(52) .. " │",
    "    │ xx" .. (" "):rep(51) .. "│",
    "    ╰" .. ("─"):rep(54) .. "╯",
    "    two",
    "  three",
    "  four",
  })
end

for _, cursor in ipairs({ 1, 3 }) do
  T["an annotation above line 1 is back with its buffer, cursor on " .. cursor] = function()
    call("annotate", { line = 1, text = "note" })
    child.api.nvim_win_set_cursor(0, { cursor, 0 })
    child.cmd("hide enew")
    child.cmd("buffer #")
    eq(screen()[1], "╭─ AI 1 ─╮")
  end
end

T["an annotation above line 1 is visible again after a jump to the top"] = function()
  child.lua([[a.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "x" }, 100))]])
  call("annotate", { line = 1, text = "a\nb" })
  child.type_keys("G")
  eq(child.fn.line("w0") > 1, true)
  child.type_keys("gg")
  eq(vim.list_slice(screen(), 1, 5), {
    "╭─ AI 1 ─╮",
    "│ a      │",
    "│ b      │",
    "╰────────╯",
    "x",
  })
  child.type_keys("<C-e>")
  eq(
    vim.list_slice(screen(), 1, 4),
    { "│ a      │", "│ b      │", "╰────────╯", "x" }
  )
end

T["editing does not undo the user's scrolling at the top"] = function()
  call("annotate", { line = 1, text = "a\nb" })
  child.type_keys("<C-e>", "<C-e>", "<C-e>", "<C-e>")
  child.api.nvim_buf_set_lines(0, 2, 2, false, { "new" })
  eq(screen(), { "one", "  two", "new", "three", "four" })
end

T["an annotation above line 1 survives a change of the window height"] = function()
  call("annotate", { line = 1, text = "a" })
  child.cmd("copen")
  child.cmd("cclose")
  eq(screen()[1], "╭─ AI 1 ─╮")
end

T["the indent follows 'tabstop'"] = function()
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "\ttwo" })
  call("annotate", { line = 2, text = "note" })
  child.bo.tabstop = 4
  eq(screen(), {
    "one",
    "    ╭─ AI 1 ─╮",
    "    │ note   │",
    "    ╰────────╯",
    "    two",
  })
end

T["the redraw check forgets a wiped buffer"] = function()
  child.lua("buf = a.nvim_get_current_buf()")
  call("annotate", { line = 1, text = "note" })
  child.cmd("bwipeout! | redraw")
  eq(child.lua_get("state.drawn[buf] == nil"), true)
end

T["the width follows the window that is left"] = function()
  call("annotate", { line = 2, text = ("x"):rep(50) })
  child.cmd("20vsplit")
  child.lua([[
    narrow = a.nvim_get_current_win()
    a.nvim_win_call(state.win, function() vim.cmd("hide enew") end)
  ]])
  screen()
  local rows = child.lua_get([[
    #a.nvim_buf_get_extmarks(a.nvim_win_get_buf(narrow), annot.ns_view, 0, -1, { details = true })[1][4].virt_lines
  ]])
  eq(rows, 3)
end

T["an annotation added in a fold while hidden shows up later"] = function()
  child.cmd("2,3fold")
  child.lua("api.toggle_annotations()")
  call("annotate", { line = 3, text = "note" })
  child.lua("api.toggle_annotations()")
  eq(screen(), {
    "one",
    "  two",
    "╭─ AI 1 ─╮",
    "│ note   │",
    "╰────────╯",
    "three",
    "four",
  })
end

for _, method in ipairs({ "clear", "clear_annotations" }) do
  T[method .. " does not take false for an omitted scope"] = function()
    call("annotate", { line = 1, text = "note" })
    eq(call(method, { scope = false }).data, { arg = "scope" })
    eq(call("get_location").annotations, 1)
  end
end

T["get_location counts the annotations of all buffers"] = function()
  call("annotate", { line = 1, text = "a" })
  child.cmd("hide enew")
  call("annotate", { line = 1, text = "b" })
  eq(call("get_location").annotations, 2)
end

T["keymaps"] = MiniTest.new_set()

T["keymaps"]["hide and clear by default"] = function()
  child.lua([[
    vim.g.mapleader = " "
    require("explore_with_ai").setup()
  ]])
  call("annotate", { line = 2, text = "note" })
  child.type_keys(" ah")
  eq(child.lua_get("state.hidden"), true)
  child.type_keys(" ac")
  eq(call("get_location").annotations, 0)
end

T["keymaps"]["can be changed or turned off one by one"] = function()
  child.lua(
    [[require("explore_with_ai").setup({ keymaps = { toggle_annotations = "gA", clear = false } })]]
  )
  eq(child.fn.maparg("gA", "n") ~= "", true)
  eq(child.fn.maparg("<leader>ah", "n"), "")
  eq(child.fn.maparg("<leader>ac", "n"), "")
end

T["keymaps"]["can all be turned off"] = function()
  child.lua([[require("explore_with_ai").setup({ keymaps = false })]])
  eq(child.fn.maparg("<leader>ah", "n") .. child.fn.maparg("<leader>ac", "n"), "")
end

T["keymaps"]["of the user survive another setup"] = function()
  child.lua([[
    vim.keymap.set("n", "<leader>ah", "ihello")
    require("explore_with_ai").setup({ keymaps = false })
  ]])
  eq(child.fn.maparg("<leader>ah", "n"), "ihello")
end

T["keymaps"]["do not replace a user's mapping unless asked to"] = function()
  child.lua([[
    vim.keymap.set("n", "<leader>ah", "ihello")
    vim.keymap.set("n", "gC", "ihello")
    require("explore_with_ai").setup({ keymaps = { clear = "gC" } })
  ]])
  eq(child.fn.maparg("<leader>ah", "n"), "ihello")
  eq(child.fn.maparg("gC", "n") ~= "ihello", true)
end

return T

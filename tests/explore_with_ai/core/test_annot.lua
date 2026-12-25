---@diagnostic disable: invisible
local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        annot = require("explore_with_ai.core.annot")
        annot.define_highlights()
        vim.api.nvim_set_hl(0, "Normal", { bg = "#101010" })
        vim.api.nvim_set_hl(0, "NormalFloat", { bg = "#202020" })
        function rows(text, width, indent, option, id)
          local border = annot._border_chars(annot._border(option or "rounded"))
          return vim.tbl_map(function(chunks)
            return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
          end, annot._virt_lines(id or 1, text, width, indent, border))
        end
      ]])
    end,
    post_once = child.stop,
  },
})

for option, expected in pairs({
  rounded = { "╭─ AI 1 ─╮", "│ abcdef │", "╰────────╯" },
  single = { "┌─ AI 1 ─┐", "│ abcdef │", "└────────┘" },
  double = { "╔═ AI 1 ═╗", "║ abcdef ║", "╚════════╝" },
  bold = { "┏━ AI 1 ━┓", "┃ abcdef ┃", "┗━━━━━━━━┛" },
  solid = { "   AI 1   ", "  abcdef  ", "          " },
  ["a,b,c,d,e,f,g,h"] = { "ab AI 1 bc", "h abcdef d", "gffffffffe" },
}) do
  T["draws the clockwise border for " .. option] = function()
    eq(child.lua_get([[rows("abcdef", 80, 0, ...)]], { option }), expected)
  end
end

T["border and title highlights layer over the body background"] = function()
  local body = "ExploreWithAiAnnotation"
  local border = { body, body .. "Border" }
  local title = { body, body .. "Title" }
  local rows = child.lua_get([[annot._virt_lines(1, "x", 80, 0, annot._border_chars("rounded"))]])
  eq(rows[1][2][2], border)
  eq(rows[1][3][2], title)
  eq(rows[1][4][2], border)
  eq(rows[2][2][2], border)
  eq(rows[2][4][2], border)
  eq(rows[3][2][2], border)
  eq(child.lua_get([[annot._virt_lines(1, "x", 80, 0, {})[1][3][2] ]]), title)
end

for _, option in ipairs({ "", "none", "shadow" }) do
  T["only the padded title and body remain for '" .. option .. "'"] = function()
    eq(child.lua_get([[rows("abcdef", 80, 2, ...)]], { option }), { "   AI 1   ", "   abcdef " })
  end
end

for _, option in ipairs({ "", "none", "shadow", "solid" }) do
  T["a transparent float gets a rounded border for '" .. option .. "'"] = function()
    child.lua([[vim.api.nvim_set_hl(0, "NormalFloat", {})]])
    eq(child.lua_get("annot._border(...)", { option }), "rounded")
  end

  T["matching linked backgrounds get a rounded border for '" .. option .. "'"] = function()
    child.lua([[vim.api.nvim_set_hl(0, "NormalFloat", { link = "Normal" })]])
    eq(child.lua_get("annot._border(...)", { option }), "rounded")
  end
end

T["the box shrinks to the longest wrapped line"] = function()
  eq(child.lua_get([[rows("abcdefgh\nx", 100, 2)]]), {
    "  ╭─ AI 1 ───╮",
    "  │ abcdefgh │",
    "  │ x        │",
    "  ╰──────────╯",
  })
end

T["the title can be longer than the body"] = function()
  eq(
    child.lua_get([[rows("x", 80, 0, "rounded", 123)]]),
    { "╭─ AI 123 ─╮", "│ x        │", "╰──────────╯" }
  )
end

T["Japanese text and blank lines keep the right border aligned"] = function()
  eq(child.lua_get([[rows("日本語\n\nあb", 80, 0)]]), {
    "╭─ AI 1 ─╮",
    "│ 日本語 │",
    "│        │",
    "│ あb    │",
    "╰────────╯",
  })
end

T["the body is capped at 80 cells"] = function()
  local rows = child.lua_get([[rows(("あ"):rep(41), 120, 0)]])
  eq(#rows, 4)
  eq(rows[2], "│ " .. ("あ"):rep(40) .. " │")
end

T["the indent shrinks to leave 20 cells for the text"] = function()
  eq(child.lua_get([[rows(("x"):rep(20), 25, 10)[2] ]]), " │ " .. ("x"):rep(20) .. " │")
end

T["a narrow window keeps the sign and reduces the indent"] = function()
  eq(child.lua_get([[rows("one\n\ntwo", 23, 4)]]), { " ▍ one", " ▍ ", " ▍ two" })
end

T["double-width border characters use the sign's display width"] = function()
  child.o.ambiwidth = "double"
  local room = 28 - child.fn.strdisplaywidth("▍ ") - 2
  eq(
    child.lua_get([[rows(("x"):rep(...), 28, 2)]], { room + 1 }),
    { "  ▍ " .. ("x"):rep(room), "  ▍ x" }
  )
end

T["even a single wide character stays inside a tiny window"] = function()
  eq(child.lua_get([[rows("あ", 2, 0)]]), { "あ" })
  eq(child.lua_get([[rows("あ", 1, 0)]]), { "" })
end

T["a narrow window has no indent"] = function()
  eq(child.lua_get([[rows("abcdef", 5, 10)]]), { "▍ abc", "▍ def" })
end

T["a mark follows its line"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    mark = annot.track(0, 2)
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "new" })
  ]])
  eq(child.lua_get("annot.line(0, mark)"), 3)
end

T["a mark on deleted last lines stays inside the buffer"] = function()
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    mark = annot.track(0, 3)
    vim.api.nvim_buf_set_lines(0, 1, -1, false, {})
  ]])
  eq(child.lua_get("annot.line(0, mark)"), 1)
end

T["an unknown mark has no line"] = function()
  eq(child.lua_get("annot.line(0, 99) == nil"), true)
end

T["the highlight groups follow float defaults and respect overrides"] = function()
  for suffix, link in pairs({
    [""] = "NormalFloat",
    Border = "FloatBorder",
    Title = "FloatTitle",
    Sign = "DiagnosticInfo",
    Id = "Comment",
  }) do
    eq(
      child.lua_get(
        [[vim.api.nvim_get_hl(0, { name = "ExploreWithAiAnnotation" .. (...) }).link]],
        { suffix }
      ),
      link
    )
  end
  child.lua([[
    vim.api.nvim_set_hl(0, "ExploreWithAiAnnotation", { link = "Normal" })
    annot.define_highlights()
  ]])
  eq(child.lua_get([[annot._border("none")]]), "rounded")
end

T["eol stacks the sign and id on the body and replaces tabs with one space"] = function()
  local body = "ExploreWithAiAnnotation"
  eq(child.lua_get([[annot._eol_text({ { id = 12, text = "a\tb" } }, 8)]]), {
    { "▍", { body, "ExploreWithAiAnnotationSign" } },
    { "a b ", body },
    { "12", { body, "ExploreWithAiAnnotationId" } },
    { " ", body },
  })
end

local function eol(items, room)
  return child.lua(
    [[
    local items, room = ...
    local chunks = annot._eol_text(items, room)
    if not chunks then
      return false
    end
    local note = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
    assert(vim.fn.strdisplaywidth(note) <= room)
    return note
  ]],
    { items, room }
  )
end

local function single(text, room, id)
  return eol({ { id = id or 1, text = text } }, room)
end

T["a short note can use fewer than 20 cells"] = function()
  eq(single("x", 5), "▍x 1 ")
  eq(single("x", 4), false)
end

T["overflow falls back below 20 cells and keeps the id at 20"] = function()
  eq(single(("x"):rep(17), 19), false)
  eq(single(("x"):rep(17), 20), "▍" .. ("x"):rep(15) .. "… 1 ")
end

T["truncation reserves every digit of the id"] = function()
  eq(single(("x"):rep(17), 20, 123), "▍" .. ("x"):rep(13) .. "… 123 ")
end

T["truncation leaves a spare cell before splitting a wide character"] = function()
  eq(single(("日"):rep(10), 20), "▍" .. ("日"):rep(7) .. "… 1 ")
end

T["truncation keeps combining characters with their base"] = function()
  local accent = "e\204\129"
  eq(single(accent:rep(17), 20), "▍" .. accent:rep(15) .. "… 1 ")
end

T["the sign and ellipsis can each take two cells"] = function()
  child.o.ambiwidth = "double"
  eq(single(("x"):rep(17), 20), "▍" .. ("x"):rep(13) .. "… 1 ")
end

T["long notes share a cap and keep both ids even with a spare cell"] = function()
  local items = { { id = 1, text = "abcdefgh" }, { id = 2, text = "ijklmnop" } }
  eq(eol(items, 21), "▍abcde… 1 ▍ijklm… 2 ")
end

T["a short note leaves the rest of its share for a longer note"] = function()
  local items = { { id = 1, text = "abcdefghijkl" }, { id = 2, text = "ok" } }
  eq(eol(items, 20), "▍abcdefghi… 1 ▍ok 2 ")
end

T["all notes fall back when the text cap drops below four cells"] = function()
  local items = {
    { id = 1, text = "first" },
    { id = 2, text = "second" },
    { id = 3, text = "third" },
  }
  eq(eol(items, 23), false)
  eq(eol(items, 24), "▍fir… 1 ▍sec… 2 ▍thi… 3 ")
end

return T

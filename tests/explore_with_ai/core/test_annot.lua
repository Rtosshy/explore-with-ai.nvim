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

T["eol highlights the title and replaces tabs with one space"] = function()
  eq(child.lua_get([[annot._eol_text({ { id = 12, text = "a\tb" } }, 13)]]), {
    { " ", "ExploreWithAiAnnotation" },
    { "AI 12:", "ExploreWithAiAnnotationTitle" },
    { " a b ", "ExploreWithAiAnnotation" },
  })
end

local function eol(text, room)
  return child.lua(
    [[
    local text, room = ...
    local chunks = annot._eol_text({ { id = 1, text = text } }, room)
    if not chunks then
      return false
    end
    local note = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
    assert(vim.fn.strdisplaywidth(note) <= room)
    return note
  ]],
    { text, room }
  )
end

T["a short note can use fewer than 20 cells"] = function()
  eq(eol("x", 9), " AI 1: x ")
  eq(eol("x", 8), false)
end

T["overflow falls back below 20 cells and truncates at 20"] = function()
  eq(eol(("x"):rep(15), 19), false)
  eq(eol(("x"):rep(15), 20), " AI 1: " .. ("x"):rep(12) .. "…")
end

T["truncation leaves a spare cell before splitting a wide character"] = function()
  eq(eol(("日"):rep(10), 21), " AI 1: " .. ("日"):rep(6) .. "…")
end

T["truncation keeps combining characters with their base"] = function()
  local accent = "e\204\129"
  eq(eol(accent:rep(15), 20), " AI 1: " .. accent:rep(12) .. "…")
end

T["the ellipsis can take two cells"] = function()
  child.o.ambiwidth = "double"
  eq(eol(("x"):rep(15), 20), " AI 1: " .. ("x"):rep(11) .. "…")
end

T["several notes share one width budget"] = function()
  local chunks =
    child.lua_get([[annot._eol_text({ { id = 1, text = "a" }, { id = 2, text = "bcdef" } }, 20)]])
  eq(chunks[6], { " bcd…", "ExploreWithAiAnnotation" })
end

return T

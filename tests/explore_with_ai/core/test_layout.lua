---@diagnostic disable: invisible
local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[layout = require("explore_with_ai.core.layout")]])
    end,
    post_once = child.stop,
  },
})

for _, case in ipairs({
  { "keeps an exact fit", "one two", 7, { "one two" } },
  { "breaks at the last blank", "one two", 6, { "one", "two" } },
  { "breaks before a blank that does not fit", "one two", 3, { "one", "two" } },
  { "drops every blank at the break", "one    two", 5, { "one", "two" } },
  { "keeps blanks inside a row", "a  b", 4, { "a  b" } },
  { "cuts a long word", "abcdefgh", 3, { "abc", "def", "gh" } },
  { "moves a word that fits on its own row", "a bcdef", 5, { "a", "bcdef" } },
  { "keeps the indent of the first row", "  - one two", 7, { "  - one", "two" } },
  { "does not leave a row with only the indent", "  abcdef", 5, { "  abc", "def" } },
  { "drops an indent as wide as the row", "    ab", 4, { "ab" } },
  { "drops an indent that leaves no room for a wide character", "  日本", 3, { "日", "本" } },
  { "returns one empty row for empty text", "", 5, { "" } },
  { "keeps blank lines", "a\n\nb\n", 5, { "a", "", "b", "" } },
  { "empties a line of blanks", "a\n          \nb", 5, { "a", "", "b" } },
  { "accepts CRLF", "a\r\nb", 5, { "a", "b" } },
  { "expands a tab to four blanks", "\ta", 9, { "    a" } },
  { "breaks between Japanese characters", "日本語です", 5, { "日本", "語で", "す" } },
  { "breaks between Japanese and a word", "関数foo", 6, { "関数", "foo" } },
  { "breaks after a word before Japanese", "foo関数", 6, { "foo関", "数" } },
  { "keeps combining characters", "e\204\129e\204\129", 1, { "e\204\129", "e\204\129" } },
  { "keeps an emoji sequence", "a👩‍💻b", 2, { "a", "👩‍💻", "b" } },
  { "gives a too wide character its own row", "日本", 1, { "日", "本" } },
  { "treats a width below one as one", "ab", 0, { "a", "b" } },
}) do
  T[case[1]] = function()
    eq(child.lua_get("layout.wrap(...)", { case[2], case[3] }), case[4])
  end
end

T["a control character is not a place to break"] = function()
  eq(child.lua_get([[layout._chars("\1")[1].wide]]), false)
end

T["never exceeds the width and never loses text"] = function()
  local bad = child.lua([[
    math.randomseed(1)
    local parts = { " ", "  ", "a", "word", "longerword", "日", "本語", "。", "e\204\129", "👩‍💻", "\n", "\t", "ｶ" }
    local function bare(text)
      return (text:gsub("%s", ""))
    end
    for _ = 1, 3000 do
      local text = {}
      for i = 1, math.random(0, 25) do
        text[i] = parts[math.random(#parts)]
      end
      text = table.concat(text)
      local width = math.random(1, 20)
      local rows = layout.wrap(text, width)
      if bare(table.concat(rows)) ~= bare(text) then
        return { "lost text", text, width, rows }
      end
      local empty = 0
      for _, line in ipairs(vim.split(text, "\n")) do
        empty = empty + (bare(line) == "" and 1 or 0)
      end
      for _, row in ipairs(rows) do
        empty = empty - (row == "" and 1 or 0)
      end
      if empty ~= 0 then
        return { "extra empty row", text, width, rows }
      end
      for _, row in ipairs(rows) do
        if vim.fn.strdisplaywidth(row) > width and #layout._chars(row) > 1 then
          return { "too wide", text, width, rows }
        end
      end
    end
  ]])
  eq(bad, vim.NIL)
end

T["wraps 10,000 characters quickly"] = function()
  local ms = child.lua([[
    local text = ("日本語 text "):rep(1000)
    local start = vim.uv.hrtime()
    layout.wrap(text, 40)
    return (vim.uv.hrtime() - start) / 1e6
  ]])
  eq(ms < 500, true)
end

return T

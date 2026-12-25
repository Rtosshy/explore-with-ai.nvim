--- Reads files as Neovim would, without opening a buffer.
---@class explore_with_ai.core.text
local M = {}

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

--- Text that is safe to send over RPC.
---@param text string
---@param detecting? boolean return nil if Neovim would not read it as UTF-8
---@return string?
function M.utf8(text, detecting)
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
    return M.utf8(bytes, true)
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
    return M.utf8(text, true)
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

--- The lines a buffer would have for these bytes. At least one, even if empty.
---@param bytes string
---@return string[]
function M.lines(bytes)
  -- Decode before splitting: a newline can span multiple bytes.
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

return M

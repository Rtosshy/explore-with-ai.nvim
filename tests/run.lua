-- Minimal, dependency-free test runner.
--
--   nvim --headless --clean -l tests/run.lua [spec files ...]
--
-- With no arguments it runs every *_spec.lua under tests/.
-- Spec files can use the globals describe / it / before_each / eq.
-- read_with_ai.* modules are reloaded for each file.

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.runtimepath:prepend(root)

local results = { passed = 0, failed = 0, failures = {} }
local stack, hooks = {}, {}

local function fullname(name)
  local parts = vim.deepcopy(stack)
  table.insert(parts, name)
  return table.concat(parts, " > ")
end

function _G.describe(name, fn)
  table.insert(stack, name)
  table.insert(hooks, {})
  fn()
  table.remove(hooks)
  table.remove(stack)
end

function _G.before_each(fn)
  table.insert(hooks[#hooks], fn)
end

function _G.it(name, fn)
  local ok, err = pcall(function()
    for _, level in ipairs(hooks) do
      for _, h in ipairs(level) do
        h()
      end
    end
    fn()
  end)
  if ok then
    results.passed = results.passed + 1
    io.stdout:write("  ok   " .. fullname(name) .. "\n")
  else
    results.failed = results.failed + 1
    table.insert(results.failures, { name = fullname(name), err = err })
    io.stdout:write("  FAIL " .. fullname(name) .. "\n")
  end
end

--- Compares expected and actual values (tables are compared by content).
function _G.eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(
      ("%sexpected: %s\n  actual: %s"):format(
        msg and (msg .. "\n  ") or "",
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

local function reset_modules()
  for name in pairs(package.loaded) do
    if name == "read_with_ai" or name:match("^read_with_ai%.") then
      package.loaded[name] = nil
    end
  end
end

local files = {}
for i = 1, #_G.arg do
  table.insert(files, vim.fs.normalize(vim.fn.fnamemodify(_G.arg[i], ":p")))
end
if #files == 0 then
  files = vim.fs.find(function(name)
    return name:match("_spec%.lua$") ~= nil
  end, { path = root .. "/tests", type = "file", limit = math.huge })
  table.sort(files)
end

for _, file in ipairs(files) do
  io.stdout:write(vim.fn.fnamemodify(file, ":.") .. "\n")
  reset_modules()
  local ok, err = pcall(dofile, file)
  if not ok then
    results.failed = results.failed + 1
    table.insert(results.failures, { name = file .. " (load)", err = err })
    io.stdout:write("  FAIL (load error)\n")
  end
end

io.stdout:write(("\n%d passed, %d failed\n"):format(results.passed, results.failed))
for _, f in ipairs(results.failures) do
  io.stdout:write(("\n[FAIL] %s\n  %s\n"):format(f.name, tostring(f.err)))
end
os.exit(results.failed == 0 and 0 or 1)

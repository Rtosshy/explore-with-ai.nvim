local child = MiniTest.new_child_neovim()
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua([[
        scope = require("explore_with_ai.core.scope")
        base = vim.fn.tempname()
        vim.fn.mkdir(base, "p")
        base = vim.uv.fs_realpath(base)
        root = base .. "/proj"
        sibling = base .. "/proj2"
        outside = base .. "/outside"
        for _, d in ipairs({
          root .. "/internal",
          root .. "/vendor/pkg",
          root .. "/sub/node_modules/pkg",
          root .. "/.git/hooks",
          root .. "/.github",
          root .. "/my_vendor",
          root .. "/third_party",
          sibling,
          outside,
        }) do
          vim.fn.mkdir(d, "p")
        end
        for _, f in ipairs({
          root .. "/main.lua",
          root .. "/internal/a.lua",
          root .. "/vendor/pkg/v.lua",
          root .. "/sub/node_modules/pkg/n.js",
          root .. "/.git/hooks/pre-commit",
          root .. "/.github/ci.yml",
          root .. "/my_vendor/ok.lua",
          root .. "/third_party/tp.lua",
          sibling .. "/s.lua",
          outside .. "/ext.lua",
        }) do
          vim.fn.writefile({ "-- test" }, f)
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["accepts files strictly inside the project root"] = function()
  eq(
    child.lua_get(
      "{scope.is_in_project(root..'/main.lua', root), scope.is_in_project(root..'/internal/a.lua', root..'/')}"
    ),
    { true, true }
  )
end

T["rejects the root itself, outside paths, and empty paths"] = function()
  eq(
    child.lua_get(
      "{scope.is_in_project(root, root), scope.is_in_project(outside..'/ext.lua', root), scope.is_in_project('', root), scope.is_in_project(root..'/main.lua', '')}"
    ),
    { false, false, false, false }
  )
end

T["rejects sibling directories that share a string prefix"] = function()
  eq(child.lua_get("scope.is_in_project(sibling..'/s.lua', root)"), false)
end

T["excludes vendor, node_modules, and .git segments by default"] = function()
  eq(
    child.lua_get([[{
      scope.is_in_project(root .. "/vendor/pkg/v.lua", root),
      scope.is_in_project(root .. "/sub/node_modules/pkg/n.js", root),
      scope.is_in_project(root .. "/.git/hooks/pre-commit", root),
      scope.is_in_project(root .. "/.github/ci.yml", root),
      scope.is_in_project(root .. "/my_vendor/ok.lua", root),
    }]]),
    { false, false, false, true, true }
  )
end

T["supports custom exclude_dirs including an empty list"] = function()
  eq(
    child.lua_get([[{
      scope.is_in_project(root .. "/vendor/pkg/v.lua", root, { "third_party" }),
      scope.is_in_project(root .. "/third_party/tp.lua", root, { "third_party/" }),
      scope.is_in_project(root .. "/vendor/pkg/v.lua", root, {}),
    }]]),
    { true, false, true }
  )
end

T["resolves symlinks for both paths and the root"] = function()
  child.lua([[
    assert(vim.uv.fs_symlink(outside, root .. "/ext_dir"))
    assert(vim.uv.fs_symlink(outside .. "/ext.lua", root .. "/ext_file.lua"))
    assert(vim.uv.fs_symlink(root .. "/vendor/pkg/v.lua", root .. "/vendored_link.lua"))
    assert(vim.uv.fs_symlink(root, base .. "/root_link"))
    assert(vim.uv.fs_symlink(root .. "/internal/a.lua", outside .. "/in_link.lua"))
  ]])
  eq(
    child.lua_get([[{
      scope.is_in_project(root .. "/ext_dir/ext.lua", root),
      scope.is_in_project(root .. "/ext_file.lua", root),
      scope.is_in_project(root .. "/vendored_link.lua", root),
      scope.is_in_project(root .. "/internal/a.lua", base .. "/root_link"),
      scope.is_in_project(outside .. "/in_link.lua", root),
    }]]),
    { false, false, false, true, true }
  )
end

T["normalizes paths that do not exist on disk yet"] = function()
  eq(
    child.lua_get([[{
      scope.is_in_project("/nonexistent/proj/sub/a.lua", "/nonexistent/proj"),
      scope.is_in_project("/nonexistent/proj2/a.lua", "/nonexistent/proj"),
      scope.is_in_project(root .. "/unwritten/file.lua", root),
      scope.is_in_project(root .. "/vendor/unwritten.lua", root),
    }]]),
    { true, false, true, false }
  )
end

T["project_root prefers the first attached LSP client's root_dir over cwd"] = function()
  child.lua([[
    vim.cmd.cd(vim.fn.fnameescape(outside))
    without_lsp = scope.project_root(0)
    id = assert(vim.lsp.start({
      name = "scoped",
      root_dir = root,
      cmd = function(dispatchers)
        return {
          is_closing = function() return false end,
          terminate = function() dispatchers.on_exit(0, 0) end,
          notify = function() return true end,
          request = function(method, _, reply)
            if method == "initialize" then
              vim.schedule(function() reply(nil, { capabilities = {} }) end)
            end
            return true, 1
          end,
        }
      end,
    }))
    assert(vim.wait(1000, function()
      local c = vim.lsp.get_client_by_id(id)
      return c and c.initialized and vim.lsp.buf_is_attached(0, id)
    end))
    with_lsp = scope.project_root(0)
  ]])
  eq(child.lua_get("{without_lsp, with_lsp}"), { child.lua_get("outside"), child.lua_get("root") })
end

return T

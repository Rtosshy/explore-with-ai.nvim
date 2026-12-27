# explore-with-ai.nvim

Read code together with an AI in the Neovim you already have open. Ask for a walkthrough, and the AI opens files, highlights the lines it is talking about, and puts short explanations between them.

![An explanation shown above highlighted lines](docs/images/annotate.png)

It can also open a called function right below the call, so that you can follow the flow without jumping between files.

![Two calls expanded in place, with their arguments in the headers](docs/images/expand.png)

Your files and buffers are never changed. Everything is drawn on top of them, and expanded calls are shown in a separate read-only buffer.

## Requirements

- macOS or Linux
- Neovim 0.12
- Go 1.27 or later, to install the MCP server
- [Claude Code](https://code.claude.com/docs), or another MCP client
- To follow definitions and references: a language server attached in Neovim
- To expand calls in place: the language server and the language's Tree-sitter parser

It is developed and tested with Go code and gopls. Other languages may work less well.

## Installation

**1. The Neovim plugin.** With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "Rtosshy/explore-with-ai.nvim",
  event = "VeryLazy",
  opts = {},
}
```

With another plugin manager, call `require("explore_with_ai").setup()` at startup. Without it, the MCP server cannot find your Neovim.

**2. The MCP server.**

```sh
go install github.com/Rtosshy/explore-with-ai.nvim/mcp/cmd/explore-with-ai-mcp@main
```

`explore-with-ai-mcp` must be on your `PATH`. `go install` puts it in `$(go env GOPATH)/bin` unless you set `GOBIN`.

**3. The Claude Code plugin.** It registers the MCP server and adds the `explore-code` skill, which tells Claude how to guide you one place at a time.

```sh
claude plugin marketplace add Rtosshy/explore-with-ai.nvim
claude plugin install explore-with-ai@explore-with-ai
```

## Getting started

1. Open a project in Neovim.
2. In another terminal, start `claude` in the same directory.
3. Ask: "Walk me through this code."

Claude shows one place and stops. Say "next" to go on, or ask about what you see.

## Keys and commands

| Key | Action |
|---|---|
| `<leader>ah` | Hide or show the explanations |
| `<leader>ac` | Clear the explanations and highlights |
| `<leader>ae` | Expand the call under the cursor in a vertical split |

| Command | Action |
|---|---|
| `:EwaiExpand` | Same as `<leader>ae` |
| `:EwaiExpand!` | Also expand nested calls within your project |

Calls in the same source function share a view. Expanding from another function replaces it.
Inside the view, the commands work like `ze` and `zE`.

In the view with expanded calls:

| Key | Action |
|---|---|
| `ze`, `<CR>` | Expand the call under the cursor, or show the rest of a long function |
| `zE` | Also expand the calls inside it, within your project |
| `zc` | Close the expansion around the cursor |
| `gd` | Leave the view and go to the definition |
| `gs` | Show the original file and line |
| `q` | Leave the view |
| `g?` | Show view keys with which-key.nvim if available. Close the built-in list with `q`, `<Esc>`, or `g?` |

## Configuration

These are the defaults:

```lua
require("explore_with_ai").setup({
  -- How long to wait for the language server.
  lsp_timeout_ms = 5000,
  -- Set a key to false to leave it unmapped, or keymaps to false for none.
  keymaps = {
    toggle_annotations = "<leader>ah",
    clear = "<leader>ac",
    expand = "<leader>ae",
  },
  view = {
    -- Not treated as your project when expanding nested calls.
    exclude_dirs = { "vendor", "node_modules", ".git" },
    -- Fold expanded functions longer than this. 0 never folds.
    fold_lines = 30,
  },
})
```

Annotations follow the colorscheme's float colors and `'winborder'`.

To change the colors, set the highlight groups `ExploreWithAiFocusLine`, `ExploreWithAiFocusWord`, `ExploreWithAiAnnotation`, `ExploreWithAiAnnotationBorder`, `ExploreWithAiAnnotationTitle`, `ExploreWithAiAnnotationSign`, and `ExploreWithAiExp1` to `ExploreWithAiExp5`.

## Troubleshooting

**`NOT_CONNECTED`**: Neovim must be running with the plugin set up, and its working directory must be the one Claude Code runs in, or a parent of it. Check with `:pwd`.

**The AI controls the wrong Neovim**: If several match, the most recently used one is chosen, and the connection stays until it closes. To choose one yourself, start Neovim with `nvim --listen /tmp/nvim.sock` and Claude Code with `EXPLORE_WITH_AI_SOCKET=/tmp/nvim.sock claude`.

**`PROTOCOL_MISMATCH`**: The Neovim plugin and the MCP server have different versions. Update the plugin and run the `go install` command again.

**`NO_LSP`**: No language server is attached to the file. Check with `:checkhealth vim.lsp`.

## Other MCP clients

Register `explore-with-ai-mcp` as a stdio server. It takes no arguments. To use Claude Code without the skill:

```sh
claude mcp add explore-with-ai -- explore-with-ai-mcp
```

Use either this or the plugin, not both, so that the tools are not registered twice.

## Development

The design is described in [docs/](docs/spec/README.md), in Japanese. See [AGENTS.md](AGENTS.md) for the commands.

## License

[MIT](LICENSE)

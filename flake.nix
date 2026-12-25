{
  description = "explore-with-ai.nvim development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    devshell = {
      url = "github:numtide/devshell";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Lua test framework; pinned here so tests never download it.
    mini-test = {
      url = "github:nvim-mini/mini.test";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      devshell,
      treefmt-nix,
      mini-test,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ devshell.overlays.default ];
        };

        # `nix fmt` formats everything; `nix flake check` fails if anything
        # is unformatted. StyLua reads its settings from stylua.toml.
        treefmt = treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";
          programs.stylua.enable = true;
          programs.gofmt.enable = true;
          programs.nixfmt.enable = true;
        };
      in
      {
        devShells.default = pkgs.devshell.mkShell {
          name = "explore-with-ai";

          packages = with pkgs; [
            # Go (MCP server)
            go_1_27
            gopls
            golangci-lint

            # Lua (plugin). neovim is deliberately not here: it would shadow
            # the user's own (configured) nvim on PATH inside this shell.
            # Tests use whatever nvim is on PATH.
            stylua
            lua-language-server
          ];

          env = [
            # Use the Go from this shell; never download another toolchain.
            {
              name = "GOTOOLCHAIN";
              value = "local";
            }
            # A GOROOT/GOBIN from another Go install (e.g. mise) would make
            # this shell's go run another version's compiler.
            {
              name = "GOROOT";
              unset = true;
            }
            {
              name = "GOBIN";
              unset = true;
            }
            # Read by tests/minimal_init.lua to put mini.test on runtimepath.
            {
              name = "EXPLORE_WITH_AI_MINI_TEST";
              value = "${mini-test}";
            }
          ];

          commands = [
            {
              category = "test";
              # Not "test": that name is the shell builtin.
              name = "test-all";
              help = "run all tests (Lua, Go unit, Go integration)";
              command = "test-lua && test-go && test-integration";
            }
            {
              category = "test";
              name = "test-lua";
              help = "Lua tests (mini.test) in headless nvim [test files ...]";
              # Files given as arguments become nvim's arglist; run only those.
              command = ''
                cd "$PRJ_ROOT" && nvim --headless --noplugin -u tests/minimal_init.lua \
                  -c "lua MiniTest.run(#vim.fn.argv() > 0 and { collect = { find_files = vim.fn.argv } } or nil)" \
                  "$@"
              '';
            }
            {
              category = "test";
              name = "test-go";
              help = "Go unit tests (no nvim)";
              command = ''cd "$PRJ_ROOT/mcp" && go test ./... "$@"'';
            }
            {
              category = "test";
              name = "test-integration";
              help = "Go tests incl. //go:build integration (starts headless nvim)";
              command = ''cd "$PRJ_ROOT/mcp" && go test -tags integration ./... "$@"'';
            }
            {
              category = "check";
              name = "vet";
              help = "go vet with and without the integration tag";
              command = ''cd "$PRJ_ROOT/mcp" && go vet ./... && go vet -tags integration ./...'';
            }
            {
              category = "check";
              name = "fmt";
              help = "format Lua, Go and Nix (treefmt)";
              command = ''treefmt "$@"'';
            }
            {
              category = "check";
              name = "fmt-check";
              help = "fail if anything is unformatted";
              command = "treefmt --fail-on-change";
            }
            {
              category = "build";
              name = "build";
              help = "build the MCP server into bin/explore-with-ai-mcp";
              command = ''cd "$PRJ_ROOT/mcp" && go build -o ../bin/explore-with-ai-mcp ./cmd/explore-with-ai-mcp'';
            }
            {
              category = "check";
              name = "precommit";
              help = "fmt-check, vet and test-all: run before committing";
              command = "fmt-check && vet && test-all";
            }
          ];

          devshell.packages = [ treefmt.config.build.wrapper ];
        };

        formatter = treefmt.config.build.wrapper;

        checks.formatting = treefmt.config.build.check self;
      }
    );
}

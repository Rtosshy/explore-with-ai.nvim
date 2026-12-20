{
  description = "read-with-ai.nvim development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    { nixpkgs, flake-utils, ... }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in
      {
        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            # Go (MCP server)
            go_1_27
            gopls
            golangci-lint

            # Lua (plugin)
            neovim
            stylua
            lua-language-server

            # Build
            gnumake
          ];

          # Use the Go from this shell; never download another toolchain.
          GOTOOLCHAIN = "local";

          # A GOROOT/GOBIN from another Go install (e.g. mise) would make this
          # shell's go run another version's compiler.
          shellHook = ''
            unset GOROOT GOBIN
          '';
        };

        formatter = pkgs.nixfmt;
      }
    );
}

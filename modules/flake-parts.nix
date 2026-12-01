{ inputs, lib, ... }:
{
  config.tack.inputs = {
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      group = "nix-foundation";
      follows.nixpkgs-lib = "nixpkgs";
    };
    import-tree = {
      url = "git+https://github.com/vic/import-tree.git";
      group = "nix-foundation";
    };
    flake-compat = {
      url = "git+https://github.com/edolstra/flake-compat.git";
      group = "nix-foundation";
    };
    flake-utils = {
      url = "github:numtide/flake-utils";
      group = "nix-foundation";
      follows.systems = "systems";
    };
  };

  imports = [ inputs.flake-parts.flakeModules.modules ];

  options.tack.inputs = lib.mkOption {
    default = { };
    type = lib.types.lazyAttrsOf (lib.types.attrsOf lib.types.anything);
    description = "Plain Tack source declarations collected by lib/render-pins.nix.";
  };
}

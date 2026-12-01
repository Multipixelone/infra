{ inputs, config, ... }:
{
  tack.inputs.nixos-wsl = {
    url = "github:nix-community/NixOS-WSL/main";
    follows = {
      nixpkgs = "nixpkgs";
      flake-compat = "flake-compat";
    };
  };
  configurations.nixos.minish.module = {
    imports =
      (with config.flake.modules.nixos; [
        base
      ])
      ++ [ inputs.nixos-wsl.nixosModules.default ];
  };
}

{ inputs, ... }:
{
  tack.inputs = {
    nixos-facter-modules = {
      url = "git+https://github.com/numtide/nixos-facter-modules.git";
      group = "platform-hardware";
    };
    nix-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      group = "platform-hardware";
    };
  };
  flake.modules = {
    nixos.interactive = {
      imports = [ inputs.nixos-facter-modules.nixosModules.facter ];
      facter.detected.dhcp.enable = false;
    };

    homeManager.base =
      { pkgs, lib, ... }:
      {
        # nixos-facter is Linux-only.
        home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.nixos-facter ];
      };
  };
}

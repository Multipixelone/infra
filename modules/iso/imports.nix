{
  inputs,
  config,
  lib,
  ...
}:
{
  tack.inputs.nixos-generators = {
    url = "github:nix-community/nixos-generators";
    group = "nixos-provisioning";
    follows.nixpkgs = "nixpkgs";
  };
  configurations.nixos.iso.module = {
    imports = with config.flake.modules; [
      "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
      nixos.interactive
      nixos.wifi
      nixos.deployAccess
    ];
    home-manager.users.${config.flake.meta.owner.username}.imports = [
      config.flake.modules.homeManager.shell
    ];

    services.openssh.settings.KbdInteractiveAuthentication = false;

    # As in upstream's no-ZFS installers, avoid the broken kernel module.
    boot.supportedFilesystems.zfs = lib.mkForce false;
    environment.systemPackages =
      let
        pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
      in
      [
        # disko's package.nix still reads the deprecated stdenv.isDarwin alias.
        # This flake sets abort-on-warn, so that warning aborts the ISO build -
        # hand disko a stdenv where the alias is a plain bool instead.
        (inputs.disko.packages.x86_64-linux.disko.override {
          stdenv = pkgs.stdenv // {
            inherit (pkgs.stdenv.hostPlatform) isDarwin;
          };
        })
      ];
  };
}

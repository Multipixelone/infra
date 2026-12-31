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
  configurations.nixos.iso.module.imports = [
    config.flake.modules.nixos.recoveryCommon
    "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
  ];

  flake.modules.nixos.recoveryNetboot = {
    # netboot-base imports netboot.nix, base and installation-device. Add
    # minimal separately: netboot-minimal overrides firmware and NetworkManager.
    imports = [
      config.flake.modules.nixos.recoveryCommon
      "${inputs.nixpkgs}/nixos/modules/installer/netboot/netboot-base.nix"
      "${inputs.nixpkgs}/nixos/modules/profiles/minimal.nix"
    ];
    documentation.man.enable = lib.mkOverride 500 true;
    system.extraDependencies = lib.mkOverride 70 [ ];
  };

  flake.modules.nixos.recoveryCommon = {
    imports = with config.flake.modules.nixos; [
      interactive
      wifi
      deployAccess
      recoveryBundle
      recoveryMounts
    ];
    home-manager.users.${config.flake.meta.owner.username} = {
      imports = [ config.flake.modules.homeManager.shell ];
      # Keep the recovery console usable without approving Zellij plugins.
      # A live boot starts with an empty permission cache every time.
      programs.zellij.enableFishIntegration = lib.mkForce false;
    };

    # The bundle owns /etc/nixos; don't copy a dummy config into its read-only tree.
    installer.cloneConfig = false;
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

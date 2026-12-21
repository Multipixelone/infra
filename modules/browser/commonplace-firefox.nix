{ config, ... }:
let
  inherit (config.flake.meta.owner) username;

  commonplaceFirefox =
    manageDefaultProfile:
    { lib, pkgs, ... }:
    let
      addon = pkgs.callPackage ../../pkgs/commonplace-firefox { };
    in
    lib.mkIf (addon != null) (
      {
        home.file."Applications/Commonplace Today.xpi".source = "${addon}/${addon.xpiPath}";
      }
      // lib.optionalAttrs manageDefaultProfile {
        # Link already manages this profile's extension list in firefox.nix.
        programs.firefox.profiles.default.extensions.packages = [ addon ];
      }
    );
in
{
  configurations.nixos.link.module.home-manager.users.${username} = commonplaceFirefox true;
  # Hylia's Homebrew Firefox uses the file for manual installation only.
  configurations.darwin.hylia.module.home-manager.users.${username} = commonplaceFirefox false;

  # Preserve the Mozilla-signed archive byte-for-byte.
  perSystem.treefmt.settings.global.excludes = [ "pkgs/commonplace-firefox/commonplace-today-*.xpi" ];
}

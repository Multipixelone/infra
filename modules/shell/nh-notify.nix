{ withSystem, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      inherit (pkgs.writers) writeFishBin;
      notify-send = lib.getExe' pkgs.libnotify "notify-send";
      nh-notify =
        name: word:
        writeFishBin name ''
          nh os ${word} $argv \
            && ${notify-send} "nixos-rebuild" "Rebuild complete" \
                --app-name nixos-rebuild
        '';
    in
    {
      packages.genswitch = nh-notify "genswitch" "switch";
      packages.gentest = nh-notify "gentest" "test";
    };
  flake.modules.homeManager.base =
    { pkgs, lib, ... }:
    {
      # `nh os switch/test` wrappers are NixOS rebuild helpers — Linux-only.
      home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux (
        withSystem pkgs.stdenv.hostPlatform.system (
          { config, ... }:
          let
            ps = config.packages;
          in
          [
            ps.genswitch
            ps.gentest
          ]
        )
      );
    };
}

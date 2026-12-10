{
  rootPath,
  withSystem,
  ...
}:
{
  nixpkgs.config.allowUnfreePackages = [ "reaper" ];
  perSystem =
    { pkgs, ... }:
    {
      packages.izotope = pkgs.callPackage "${rootPath}/pkgs/izotope" { };
    };
  flake.modules.homeManager.gaming =
    { pkgs, ... }:
    let
      izotope = withSystem pkgs.stdenv.hostPlatform.system (psArgs: psArgs.config.packages.izotope);
    in
    {
      # WAV opens in iZotope RX (exact keys beat mpv's audio/* glob).
      # audio/x-wav is the type the izotope desktop entry declares; its
      # canonical form in shared-mime-info is audio/vnd.wave.
      xdg.mimeApps.defaultApplications = {
        "audio/vnd.wave" = [ "izotope-rx-11.desktop" ];
        "audio/wav" = [ "izotope-rx-11.desktop" ];
        "audio/x-wav" = [ "izotope-rx-11.desktop" ];
      };
      home.packages = with pkgs; [
        (reaper.override { jackLibrary = pipewire.jack; })
        yabridge
        yabridgectl
        (izotope.override { location = "/home/tunnel/.izotope11"; })
      ];
    };
}

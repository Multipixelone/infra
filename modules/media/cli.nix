{
  flake.modules.homeManager = {
    base =
      { pkgs, lib, ... }:
      {
        home.packages =
          (with pkgs; [
            ffmpeg
            gifski
          ])
          # imv is a Wayland/X11 image viewer — Linux-only.
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.imv ];
      };
    desktop =
      { pkgs, ... }:
      {
        home.packages = [ pkgs.ani-cli ];
      };
  };
}

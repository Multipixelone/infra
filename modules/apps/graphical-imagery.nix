{
  flake.modules.homeManager.gui =
    { pkgs, ... }:
    {
      home.packages = with pkgs; [
        exiftool
        gimp
        imagemagick
        imv
        # inkscape
        jpeginfo
        wl-color-picker
      ];
    };
}

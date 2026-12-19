{
  lib,
  ...
}:
{
  flake.modules.homeManager = {
    base = {
      gtk.gtk4.theme = null;
      stylix.targets = {
        river.enable = false;
        rofi.enable = false;
        waybar.enable = false;
        hyprpaper.enable = false;
        hyprland.enable = false;
        hyprlock.enable = false;
        kde.enable = lib.mkDefault false;
        gtk.enable = false;
        mako.enable = false;
        spicetify.enable = false;
        fzf.enable = false;
        bat.enable = false;
        btop.enable = false;
        helix.enable = false;
        starship.enable = false;
        yazi.enable = false;
        mangohud.enable = false;
        qt.enable = false;
        opencode.enable = false;
        # Disabled: inject nixpkgs overlays into HM scope (non-functional
        # with useGlobalPkgs=true); NixOS-level stylix already handles these.
        nixos-icons.enable = false;
        gtksourceview.enable = false;
      };
    };
    gui =
      { pkgs, ... }:
      {
        stylix.targets.kde.enable = true;
        gtk = {
          enable = true;
          iconTheme = lib.mkForce {
            package = pkgs.catppuccin-papirus-folders;
            name = "Papirus-Dark";
          };
          gtk3.extraConfig = {
            gtk-xft-antialias = 1;
            gtk-xft-hinting = 1;
            gtk-xft-hintstyle = "hintslight";
            gtk-xft-rgba = "rgb";
            gtk-application-prefer-dark-theme = 1;
          };
          gtk4.extraConfig.gtk-application-prefer-dark-theme = 1;
          gtk2.extraConfig = ''
            gtk-xft-antialias=1
            gtk-xft-hinting=1
            gtk-xft-hintstyle="hintslight"
            gtk-xft-rgba="rgb"
          '';
          #font = (pkgs.callPackage ../pkgs/pragmata/default.nix {});
        };
        qt = {
          enable = true;
          # Plasma platform theme reads the Stylix kde target's kdeglobals
          # (colour scheme, fonts, icons) for KDE apps such as Dolphin;
          # widgets still draw with Kvantum via QT_STYLE_OVERRIDE.
          platformTheme.name = lib.mkForce "kde";
          style.name = lib.mkForce "kvantum";
        };
        home.packages = with pkgs; [
          qt5.qttools
          qt6Packages.qtstyleplugin-kvantum
          libsForQt5.qtstyleplugin-kvantum
          kdePackages.plasma-integration.qt5
        ];
      };
  };
}

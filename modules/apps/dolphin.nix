{ lib, ... }:
{
  flake.modules = {
    nixos.pc =
      { pkgs, ... }:
      {
        # Dolphin's "Open With" and service menus need an applications.menu;
        # outside Plasma none exists, so expose Plasma's.
        environment.etc."xdg/menus/applications.menu".source =
          "${pkgs.kdePackages.plasma-workspace}/etc/xdg/menus/plasma-applications.menu";
        # kio-admin ("Open as Administrator") needs its system D-Bus service
        # and polkit action registered system-wide.
        environment.systemPackages = [ pkgs.kdePackages.kio-admin ];
        services.dbus.packages = [ pkgs.kdePackages.kio-admin ];
      };

    homeManager.gui =
      { pkgs, ... }:
      {
        home.packages = with pkgs.kdePackages; [
          dolphin
          dolphin-plugins
          kio-extras
          kio-fuse
          kio-admin
          kdegraphics-thumbnailers
          ffmpegthumbs
          qtimageformats
          qtsvg
          kimageformats
          kde-cli-tools
          breeze-icons
          konsole
          qtwayland
          ark
        ];

        # Dolphin reads its terminal and icon theme from kdeglobals. Stylix's
        # kde target ships kdeglobals via XDG_CONFIG_DIRS; these keys are
        # written to the user file with kwriteconfig6, so neither owns the
        # other's file.
        qt.kde.settings.kdeglobals = {
          General = {
            TerminalApplication = "footclient";
            TerminalService = "footclient.desktop";
          };
          Icons.Theme = "Papirus-Dark";
        };

        xdg.mimeApps.defaultApplications = {
          "inode/directory" = [ "org.kde.dolphin.desktop" ];
        }
        // lib.genAttrs [
          "application/zip"
          "application/x-7z-compressed"
          "application/vnd.rar"
          "application/x-tar"
          "application/x-compressed-tar"
          "application/gzip"
          "application/zstd"
          "application/x-zstd-compressed-tar"
          "application/x-xz"
          "application/x-xz-compressed-tar"
          "application/x-bzip2"
          "application/x-bzip2-compressed-tar"
        ] (_: [ "org.kde.ark.desktop" ]);
      };
  };
}

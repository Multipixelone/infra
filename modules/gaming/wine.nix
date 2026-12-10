{ inputs, ... }:
{
  flake.modules = {
    nixos.gaming =
      { pkgs, ... }:
      {
        imports = [
          inputs.nix-gaming.nixosModules.wine
        ];
        programs.wine = {
          enable = true;
          # package = inputs.nix-gaming.packages.${pkgs.stdenv.hostPlatform.system}.wine-cachyos;
          package = pkgs.wine-staging;
          binfmt = true;
          ntsync = true;
        };

      };
    homeManager.gaming =
      { pkgs, ... }:
      {
        # Stop wine prefixes from writing wine-extension-*.desktop handlers
        # and MIME associations into ~/.local/share.
        home.sessionVariables.WINEDLLOVERRIDES = "winemenubuilder.exe=d";
        systemd.user.sessionVariables.WINEDLLOVERRIDES = "winemenubuilder.exe=d";
        # Nexus "Mod Manager Download" links; desktop file is installed by MO2.
        xdg.mimeApps.defaultApplications."x-scheme-handler/nxm" = [
          "modorganizer2-nxm-handler.desktop"
        ];
        home.packages = [
          inputs.nix-gaming.packages.${pkgs.stdenv.hostPlatform.system}.winetricks-git
          pkgs.protontricks
          pkgs.umu-launcher
        ];
      };
  };
}

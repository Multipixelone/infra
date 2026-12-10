{
  flake.modules.homeManager.gui =

    {
      pkgs,
      config,
      ...
    }:
    let
      # xdg-utils as a runtime dependency: https://github.com/NixOS/nixpkgs/pull/181171
      # see on postFixup instead of postInstall: https://github.com/NixOS/nixpkgs/pull/285233
      xdg-mimeo = pkgs.xdg-utils.overrideAttrs (_old: {
        postFixup = ''
          cp ${pkgs.mimeo}/bin/mimeo $out/bin/xdg-open
        '';
      });
    in
    {
      # MIME defaults live with the module that installs each app (one module
      # per MIME type: HM concatenates list values across modules). Values are
      # full desktop-file IDs. Only the generic image viewer is owned here.
      xdg = {
        enable = true;
        cacheHome = config.home.homeDirectory + "/.local/cache";

        mimeApps = {
          enable = true;
          # Only claim formats Loupe declares; leave project files to editors.
          defaultApplicationPackages = [ pkgs.loupe ];
        };

        # Terminal=true desktop entries (yazi, Helix) need a terminal when
        # opened via xdg-open/mimeo outside a tty. Mimeo reads only line one.
        configFile."mimeo/default_arguments.txt".text = "--term 'footclient -e'";

        userDirs = {
          enable = true;
          setSessionVariables = true;
          extraConfig = {
            SCREENSHOTS = "${config.xdg.userDirs.pictures}/Screenshots";
          };
        };
      };
      home.packages = [
        pkgs.mimeo
        pkgs.loupe
        xdg-mimeo
      ];
    };
}

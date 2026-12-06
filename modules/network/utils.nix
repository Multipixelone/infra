{
  flake.modules.nixos.base.programs.bandwhich.enable = true;
  flake.modules.homeManager = {
    base =
      { pkgs, lib, ... }:
      {
        home.packages =
          (with pkgs; [
            bind # for dig
            curl
            gping
            inetutils
            mosh
            socat
          ])
          # Linux-only network tooling.
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.ethtool ];
      };
    desktop =
      { pkgs, lib, ... }:
      {
        # Linux-only wireless auditing; desktop/laptop only.
        home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.wifite2 ];
      };
  };
}

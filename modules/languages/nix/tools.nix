{
  flake.modules.homeManager = {
    base =
      { pkgs, ... }:
      {
        home.packages = with pkgs; [
          #nix-melt
          nurl
        ];
      };
    desktop =
      { pkgs, ... }:
      {
        home.packages = [ pkgs.nix-prefetch-scripts ];
      };
  };
}

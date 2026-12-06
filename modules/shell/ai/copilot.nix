{
  perSystem =
    { pkgs, ... }:
    {
      make-shells.default.packages = [
        pkgs.bash
      ];
    };
  nixpkgs.config.allowUnfreePackages = [ "github-copilot-cli" ];
  flake.modules.homeManager.desktop =
    { pkgs, ... }:
    {
      home.packages = [
        pkgs.github-copilot-cli
      ];
    };
}

{
  caches = [
    {
      url = "https://prismlauncher.cachix.org";
      key = "prismlauncher.cachix.org-1:9/n/FGyABA2jLUVfY+DEp4hKds/rwO+SCOtbOkDzd+c=";
    }
    {
      url = "https://nix-gaming.cachix.org";
      key = "nix-gaming.cachix.org-1:nbjlureqMbRAxR1gJ/f3hxemL9svXaZF/Ees8vCUUs4=";
    }
  ];
  tack.inputs = {
    nix-gaming = {
      url = "github:fufexan/nix-gaming";
      group = "gaming-stack";
      exclude_follow = [ "*" ];
      follows = {
        nixpkgs = "nixpkgs";
        flake-parts = "flake-parts";
      };
    };
  };
  nixpkgs.config.allowUnfreePackages = [
    "vintagestory"
  ];
  flake.modules.homeManager.gaming =
    { pkgs, ... }:
    {
      home.packages = [
        # 2026-11-07: removed from nixpkgs
        # pkgs.balatro-mod-manager
        pkgs.prismlauncher
        pkgs.sgdboop
        pkgs.vintagestory
      ];
    };
}

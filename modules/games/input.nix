{
  tack.inputs.nix-minecraft = {
    # The maintained nix-minecraft repository (Infinidim-Enterprises is a 404).
    url = "github:Infinidoge/nix-minecraft";
    group = "gaming-stack";
    follows = {
      nixpkgs = "nixpkgs";
      systems = "systems";
      flake-compat = "flake-compat";
    };
  };
}

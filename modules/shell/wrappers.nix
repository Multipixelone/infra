{ inputs, ... }:
{
  tack.inputs.wrappers = {
    url = "git+https://github.com/BirdeeHub/nix-wrapper-modules.git";
    group = "nix-foundation";
    follows.nixpkgs = "nixpkgs";
  };
  imports = [ inputs.wrappers.flakeModules.wrappers ];
  perSystem = {
    wrappers.control_type = "build";
  };
}

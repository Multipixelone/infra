{
  inputs,
  ...
}:
{
  tack.inputs.khinsider = {
    url = "github:Multipixelone/khinsider/nix-build";
    group = "music-workflow";
    follows.nixpkgs = "nixpkgs";
    follows.flake-utils = "flake-utils";
  };
  flake.modules.homeManager.media =
    { pkgs, ... }:
    {
      home.packages = [
        # The input installs only bin/khinsider, not a Python distribution.
        (inputs.khinsider.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs {
          dontCheckPythonMetadata = true;
        })
      ];
    };
}

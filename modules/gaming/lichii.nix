{
  lib,
  rootPath,
  inputs,
  pinMetadata,
  # withSystem,
  ...
}:
{
  tack.inputs.lichii = {
    url = "github:zortos293/Lichii/nx2";
    type = "fetch";
    group = "gaming-stack";
  };
  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      packages.lichii = pkgs.callPackage "${rootPath}/pkgs/lichii" {
        src = inputs.lichii;
        inherit (pinMetadata.lichii) rev;
      };
    };

  flake.modules.homeManager.gaming =
    # { pkgs, ... }:
    {
      home.packages = [
        # (withSystem pkgs.stdenv.hostPlatform.system (psArgs: psArgs.config.packages.lichii))
      ];
    };
}

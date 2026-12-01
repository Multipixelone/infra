{
  inputs,
  lib,
  ...
}:
let
  polyModule = {
    stylix = {
      enable = true;
      enableReleaseChecks = false;
    };
  };
in
{
  tack.inputs.stylix = {
    url = "git+https://github.com/danth/stylix.git";
    group = "look-and-feel";
    follows = {
      flake-parts = "flake-parts";
      nixpkgs = "nixpkgs";
      nur = "nur";
      systems = "systems";
      tinted-schemes = "tinted-schemes";
    };
  };
  flake.modules = {
    nixos.base = {
      imports = [
        inputs.stylix.nixosModules.stylix
        polyModule
      ];
      stylix.homeManagerIntegration.autoImport = false;
      stylix.targets.kmscon.enable = false;
    };

    homeManager.base = {
      imports = [
        inputs.stylix.homeModules.stylix
        polyModule
      ];
    };

    nixOnDroid.base = {
      imports = [
        inputs.stylix.nixOnDroidModules.stylix
        polyModule
      ];
    };

    nixvim.base = nixvimArgs: {
      # https://github.com/danth/stylix/pull/415#issuecomment-2832398958
      imports = lib.optional (
        nixvimArgs ? homeConfig
      ) nixvimArgs.homeConfig.stylix.targets.nixvim.exportedModule;
    };
  };
}

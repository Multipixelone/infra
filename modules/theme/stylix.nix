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
    # Stay before f28cc476 until Tack resolves base16.nix's implicit nixpkgs input.
    url = "git+https://github.com/danth/stylix.git?rev=b0ea0cbc7a110bf9ae58f416c64a1550b6065106";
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

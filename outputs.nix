{ inputs, pinMetadata }:
inputs.flake-parts.lib.mkFlake
  {
    inherit inputs;
    specialArgs = { inherit pinMetadata; };
  }
  {
    # `systems` is declared in modules/systems.nix.
    imports = [ (inputs.import-tree ./modules) ];
    _module.args.rootPath = inputs.self;
  }

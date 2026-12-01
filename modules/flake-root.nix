{
  inputs,
  ...
}:
{
  tack.inputs.flake-root = {
    url = "github:srid/flake-root";
    group = "nix-foundation";
  };
  imports = [
    inputs.flake-root.flakeModule
  ];

  perSystem =
    {
      config,
      ...
    }:
    {
      make-shells.default = {
        inputsFrom = [
          config.flake-root.devShell
        ];
      };
    };
}

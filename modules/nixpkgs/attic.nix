{ inputs, ... }:
{
  flake.modules.nixos.base =
    { config, ... }:
    {
      config = {
        age.secrets = {
          "nix" = {
            file = "${inputs.secrets}/github/nix.age";
            mode = "440";
            owner = "tunnel";
            group = "users";
          };
        };
        nix = {
          extraOptions = ''
            !include ${config.age.secrets.nix.path}
          '';
        };
      };
    };
}

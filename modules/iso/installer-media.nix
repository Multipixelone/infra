{ lib, ... }:
{
  flake.modules.nixos.recoveryCommon =
    { config, ... }:
    {
      # Portable media has no host keys to decrypt secrets at activation.
      assertions = [
        {
          assertion = (config.age.secrets or { }) == { };
          message = "Recovery media must not declare system age secrets.";
        }
        {
          assertion = lib.all (user: (user.age.secrets or { }) == { }) (
            lib.attrValues (config.home-manager.users or { })
          );
          message = "Recovery media must not declare Home Manager age secrets.";
        }
      ];
    };
}

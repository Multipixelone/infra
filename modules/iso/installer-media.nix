{ lib, ... }:
{
  configurations.nixos.iso.module =
    { config, ... }:
    {
      # Portable media has no host keys to decrypt secrets at activation.
      assertions = [
        {
          assertion = (config.age.secrets or { }) == { };
          message = "The recovery ISO must not declare system age secrets.";
        }
        {
          assertion = lib.all (user: (user.age.secrets or { }) == { }) (
            lib.attrValues (config.home-manager.users or { })
          );
          message = "The recovery ISO must not declare Home Manager age secrets.";
        }
      ];
    };
}

{ config, lib, ... }:
{
  flake.modules.nixos.recoveryCommon = {
    services.getty.autologinUser = lib.mkForce config.flake.meta.owner.username;
  };
}

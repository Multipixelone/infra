{ config, lib, ... }:
{
  configurations.nixos.iso.module = {
    services.getty.autologinUser = lib.mkForce config.flake.meta.owner.username;
  };
}

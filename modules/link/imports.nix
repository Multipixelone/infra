{ config, ... }:
{
  configurations.nixos.link.module = {
    imports = with config.flake.modules.nixos; [
      audio-output
      efi
      gaming
    ];
    # Keep exactly one Beets library/database: only Link gets the Beets HM
    # fragment (library config, secrets, timers, and services).
    home-manager.users.${config.flake.meta.owner.username}.imports = [
      config.flake.modules.homeManager.beets
    ];
  };
}

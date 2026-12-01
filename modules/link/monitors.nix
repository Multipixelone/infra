{ config, ... }:
{
  configurations.nixos.link.module.home-manager.users.${config.flake.meta.owner.username}.wayland.windowManager.hyprland.settings.monitor =
    [
      {
        output = "eDP-1";
        mode = "preferred";
        position = "auto";
        scale = 1.6;
      }
    ];
}

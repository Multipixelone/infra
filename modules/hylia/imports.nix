{ config, ... }:
{
  configurations.darwin.hylia.module = {
    imports = with config.flake.modules.darwin; [
      base
    ];
    # Cross-platform desktop/laptop-only HM tooling (Hylia is the only Darwin host).
    home-manager.users.${config.flake.meta.owner.username}.imports = [
      config.flake.modules.homeManager.desktop
    ];
  };
}

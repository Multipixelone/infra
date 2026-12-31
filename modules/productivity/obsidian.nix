{
  nixpkgs.config.allowUnfreePackages = [ "obsidian" ];
  flake.modules.homeManager.gui =
    { pkgs, lib, ... }:
    {
      home.packages = [
        pkgs.obsidian
      ];
      systemd.user.services.obsidian = {
        Unit = {
          Description = "Obsidian session startup (CLI + REST API)";
          After = [ "graphical-session.target" ];
          PartOf = [ "graphical-session.target" ];
          ConditionEnvironment = "WAYLAND_DISPLAY";
        };
        Install.WantedBy = [ "graphical-session.target" ];
        Service = {
          Type = "simple";
          ExecStart = lib.getExe pkgs.obsidian;
          # A second launch hands off to the running instance and exits successfully.
          Restart = "on-failure";
          RestartSec = 10;
        };
      };
    };
}

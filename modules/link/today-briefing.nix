{ config, inputs, ... }:
let
  inherit (config.flake.meta.owner) username;
  producer = inputs.commutecompass;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      options.programs.today.speech.enable = lib.mkEnableOption ''
        the local eSpeak NG and PipeWire tools for explicit Today briefing speech on Linux
      '';
      config = lib.mkIf config.programs.today.speech.enable {
        assertions = [
          {
            assertion = pkgs.stdenv.hostPlatform.isLinux && config.programs.today.enable;
            message = "programs.today.speech.enable requires programs.today.enable on Linux.";
          }
        ];
        home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          pkgs.espeak-ng
          pkgs.pipewire
        ];
      };
    };

  configurations.nixos.link.module =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.todayBriefing;
      commute = config.services.commutecompass;
      daemonSource = "${producer.outPath}/src/commutecompass/alarm_daemon.py";
      hasWakeHook =
        producer ? outPath
        && builtins.pathExists daemonSource
        && lib.hasInfix "COMMUTECOMPASS_WAKE_DISMISSED_EXEC" (builtins.readFile daemonSource);
      dispatch = pkgs.writeShellScript "today-wake-briefing-dispatch" ''
        exec ${lib.getExe' pkgs.systemd "systemctl"} --user --no-block start today-wake-briefing.service
      '';
    in
    {
      options.services.todayBriefing.wake.enable = lib.mkEnableOption ''
        a local spoken Today briefing after the CommuteCompass wake window is dismissed at the desktop
      '';

      config = lib.mkIf cfg.wake.enable {
        assertions = [
          {
            assertion = commute.enable && commute.alarm.enable && commute.user == username;
            message = "Today wake briefing requires the CommuteCompass alarm running as the desktop user.";
          }
          {
            assertion = hasWakeHook;
            message = "Today wake briefing requires CommuteCompass with the explicit wake dismissal hook.";
          }
        ];

        systemd.services.commutecompass-alarm.environment.COMMUTECOMPASS_WAKE_DISMISSED_EXEC =
          toString dispatch;

        home-manager.users.${username} =
          { config, ... }:
          let
            speak = pkgs.writeShellScript "today-wake-briefing" ''
              export XDG_CACHE_HOME=${lib.escapeShellArg config.xdg.cacheHome}
              export PATH=${
                lib.makeBinPath [
                  pkgs.espeak-ng
                  pkgs.pipewire
                ]
              }
              exec ${lib.getExe config.programs.today.package} --briefing --speak
            '';
          in
          {
            systemd.user.services.today-wake-briefing = {
              Unit = {
                Description = "Speak the current locally cached Today briefing";
                Requisite = [ "graphical-session.target" ];
                After = [ "graphical-session.target" ];
                PartOf = [ "graphical-session.target" ];
              };
              Service = {
                Type = "oneshot";
                ExecStart = toString speak;
                TimeoutStartSec = "130s";
                NoNewPrivileges = true;
                RestrictAddressFamilies = [ "AF_UNIX" ];
                UMask = "0077";
              };
            };
          };
      };
    };
}

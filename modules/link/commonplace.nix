{ config, ... }:
let
  inherit (config.flake.meta.owner) username;
in
{
  configurations.nixos.link.module = {
    home-manager.users.${username} =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        # Runtime paths only: never copy the checkout or vault into the store.
        vault = "${config.home.homeDirectory}/Documents/commonplace";
        checkout = "${vault}/.commonplace";
        python = pkgs.python3.withPackages (ps: [
          ps.jsonschema
          ps.referencing
          ps.rfc3339-validator
        ]);
        publish = pkgs.writeShellScript "commonplace-context" ''
          unset PYTHONPATH NIX_PYTHONPATH NIX_PYTHONPREFIX NIX_PYTHONEXECUTABLE
          export PYTHONTZPATH=${pkgs.tzdata}/share/zoneinfo
          export XDG_CACHE_HOME=${lib.escapeShellArg config.xdg.cacheHome}
          exec ${python}/bin/python3 -B -s -E -m commonplace.publish \
            --vault ${lib.escapeShellArg vault} \
            --today ${lib.escapeShellArg (lib.getExe config.programs.today.package)}
        '';
      in
      {
        systemd.user.services.commonplace-context = {
          Unit.Description = "Publish private Commonplace context from the local Today cache";
          Service = {
            Type = "oneshot";
            WorkingDirectory = checkout;
            ExecStart = toString publish;
            TimeoutStartSec = "10s";
            NoNewPrivileges = true;
            RestrictAddressFamilies = [ "AF_UNIX" ];
            UMask = "0077";
            # Leave failures visible through the unit status without logging private data.
            StandardOutput = "null";
            StandardError = "null";
          };
        };

        systemd.user.timers.commonplace-context = {
          Unit.Description = "Publish Commonplace context on login and every 30 seconds";
          Timer = {
            OnStartupSec = "1s";
            OnUnitActiveSec = "30s";
            AccuracySec = "1s";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
  };
}

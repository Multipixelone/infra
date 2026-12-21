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
        today = lib.getExe config.programs.today.package;
        beets = config.programs.beets.settings;
        # Reuse Link's configured Home Manager wrapper, not the bare Listen package.
        listen = lib.findFirst (
          pkg: lib.getName pkg == "listen"
        ) (throw "Commonplace music requires Link's configured Listen wrapper") config.home.packages;
        musicState = "commonplace-music";
        preparedName = "prepared.json";

        contextDependencies = ps: [
          ps.jsonschema
          ps.referencing
          ps.rfc3339-validator
        ];
        python = pkgs.python3.withPackages contextDependencies;
        musicPython = pkgs.python3.withPackages (
          ps:
          contextDependencies ps
          ++ [
            ps.pillow
            ps.plexapi
          ]
        );
        pythonEnvironment = ''
          # Clear inherited paths before the Nix Python wrapper initializes its own.
          unset PYTHONPATH NIX_PYTHONPATH NIX_PYTHONPREFIX NIX_PYTHONEXECUTABLE
          export PYTHONTZPATH=${pkgs.tzdata}/share/zoneinfo
          export XDG_CACHE_HOME=${lib.escapeShellArg config.xdg.cacheHome}
        '';
        publish = pkgs.writeShellScript "commonplace-context" ''
          ${pythonEnvironment}
          exec ${python}/bin/python3 -B -s -E -m commonplace.publish \
            --vault ${lib.escapeShellArg vault} \
            --today ${lib.escapeShellArg today} \
            --music "$1"
        '';
        prepareMusic = pkgs.writeShellScript "commonplace-music" ''
          ${pythonEnvironment}
          export PLEXAPI_CONFIG_PATH=${lib.escapeShellArg config.age.secrets.plexapi.path}
          exec ${musicPython}/bin/python3 -B -s -E -m commonplace.music_worker \
            --today ${lib.escapeShellArg today} \
            --listen ${lib.escapeShellArg (lib.getExe' listen "listen")} \
            --database ${lib.escapeShellArg beets.library} \
            --music-root ${lib.escapeShellArg beets.directory} \
            --server alexandria \
            --section Music \
            --output "$STATE_DIRECTORY/${preparedName}"
        '';
      in
      {
        systemd.user.services.commonplace-context = {
          Unit.Description = "Publish private Commonplace context from the local Today cache";
          Service = {
            Type = "oneshot";
            WorkingDirectory = checkout;
            # %S is the user manager's state directory root, also used by StateDirectory.
            ExecStart = "${publish} %S/${musicState}/${preparedName}";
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

        # Music failures and slow reads must not delay the context publisher.
        systemd.user.services.commonplace-music = {
          Unit.Description = "Prepare private Commonplace music from the local Beets queue and Plex";
          Service = {
            Type = "oneshot";
            WorkingDirectory = checkout;
            ExecStart = toString prepareMusic;
            TimeoutStartSec = "90s";
            TimeoutStartFailureMode = "kill";
            KillMode = "control-group";
            StateDirectory = musicState;
            StateDirectoryMode = "0700";
            NoNewPrivileges = true;
            PrivateUsers = true;
            # StateDirectory remains writable; the vault, cache, database and art do not.
            ProtectSystem = "strict";
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
            UMask = "0077";
            StandardOutput = "null";
            StandardError = "null";
          };
        };

        systemd.user.timers.commonplace-music = {
          Unit.Description = "Prepare Commonplace music on login and every five minutes";
          Timer = {
            OnStartupSec = "15s";
            OnUnitActiveSec = "5m";
            AccuracySec = "1s";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
  };
}

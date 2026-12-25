{ config, inputs, ... }:
let
  inherit (config.flake.meta.owner) username;
  # Until commonplace/ankiweb-key.age lands in nix-secrets, the study worker
  # and the publisher's --study input are both absent.
  ankiSecretFile = "${inputs.secrets}/commonplace/ankiweb-key.age";
  ankiEnabled = builtins.pathExists ankiSecretFile;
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
        ankiState = "commonplace-anki";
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
        # Anki's lib output bundles its own copies of its Python dependencies,
        # including jsonschema and referencing, so merging it into the
        # environment would collide. A .pth file appends it to sys.path instead:
        # it survives -E, and the environment's own packages take precedence.
        # Use Anki's interpreter, which its compiled modules are built against.
        ankiPython = pkgs.anki.python.withPackages (
          ps:
          contextDependencies ps
          ++ [
            (ps.toPythonModule (
              pkgs.writeTextDir "${ps.python.sitePackages}/anki-lib.pth" ''
                ${pkgs.anki.lib}/${ps.python.sitePackages}
              ''
            ))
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
            --music "$1"${lib.optionalString ankiEnabled " --study \"$2\""}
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
        prepareStudy = pkgs.writeShellScript "commonplace-anki" ''
          ${pythonEnvironment}
          exec ${ankiPython}/bin/python3 -B -s -E -m commonplace.anki_worker \
            --state-dir "$STATE_DIRECTORY" \
            --key-file ${lib.escapeShellArg config.age.secrets.ankiweb-key.path} \
            --deck Daily \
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
            ExecStart =
              "${publish} %S/${musicState}/${preparedName}"
              + lib.optionalString ankiEnabled " %S/${ankiState}/${preparedName}";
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

        age.secrets.ankiweb-key = lib.mkIf ankiEnabled { file = ankiSecretFile; };

        # Syncs its own private collection copy; the desktop Anki is not involved.
        systemd.user.services.commonplace-anki = lib.mkIf ankiEnabled {
          Unit = {
            Description = "Prepare private Commonplace study counts from AnkiWeb";
            # Best-effort ordering: a start before the key exists is retried
            # on the next tick.
            After = [ "agenix.service" ];
          };
          Service = {
            Type = "oneshot";
            WorkingDirectory = checkout;
            ExecStart = toString prepareStudy;
            # The first run downloads the whole collection.
            TimeoutStartSec = "3m";
            TimeoutStartFailureMode = "kill";
            KillMode = "control-group";
            StateDirectory = ankiState;
            StateDirectoryMode = "0700";
            NoNewPrivileges = true;
            PrivateUsers = true;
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

        systemd.user.timers.commonplace-anki = lib.mkIf ankiEnabled {
          Unit.Description = "Prepare Commonplace study counts on login and every 15 minutes";
          Timer = {
            OnStartupSec = "30s";
            OnUnitActiveSec = "15m";
            AccuracySec = "1s";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
  };
}

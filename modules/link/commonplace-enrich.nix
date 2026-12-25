{
  config,
  inputs,
  ...
}:
let
  inherit (config.flake.meta.owner) username;
  # Gate the whole worker on its pinned secret, as modules/link/honcho.nix
  # gates Honcho: until commonplace/enrich-omniroute.age lands in nix-secrets,
  # this module contributes nothing and Link keeps exactly today's
  # configuration. The context and music workers stay in commonplace.nix.
  enrichSecretFile = "${inputs.secrets}/commonplace/enrich-omniroute.age";
  enrichEnabled = builtins.pathExists enrichSecretFile;
in
{
  configurations.nixos.link.module =
    { config, lib, ... }:
    let
      # The Today plan socket, from the same option the deployed Today service
      # and the Private API use. Home Manager cannot read host options, so
      # capture it here, at the NixOS module level, for the user unit below.
      planSocket = config.services.commutecompass.today.socketPath;
    in
    lib.mkIf enrichEnabled {
      assertions = [
        {
          assertion = config.services.commutecompass.today.enable;
          message = "Commonplace enrich requires services.commutecompass.today.enable.";
        }
      ];

      home-manager.users.${username} =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          # Runtime paths only, as in commonplace.nix: never copy the
          # checkout or vault into the store.
          vault = "${config.home.homeDirectory}/Documents/commonplace";
          checkout = "${vault}/.commonplace";
          # The one Beets library the music worker also reads, wired exactly
          # as its --database argument: modules/media/beets.nix owns the path
          # (Link's ~/.config/beets/library.db). Opened mode=ro for MusicBrainz
          # IDs, so ProtectHome=read-only below is all the access it needs.
          beetsLibrary = config.programs.beets.settings.library;

          # The context publisher's dependency stack plus YAML for entry
          # frontmatter, under the same clean-Python discipline.
          enrichDependencies = ps: [
            ps.jsonschema
            ps.plexapi
            ps.pyyaml
            ps.referencing
            ps.rfc3339-validator
          ];
          enrichPython = pkgs.python3.withPackages enrichDependencies;
          pythonEnvironment = ''
            # Clear inherited paths before the Nix Python wrapper initializes its own.
            unset PYTHONPATH NIX_PYTHONPATH NIX_PYTHONPREFIX NIX_PYTHONEXECUTABLE
            export PYTHONTZPATH=${pkgs.tzdata}/share/zoneinfo
            export XDG_CACHE_HOME=${lib.escapeShellArg config.xdg.cacheHome}
            export PLEXAPI_CONFIG_PATH=${lib.escapeShellArg config.age.secrets.plexapi.path}
            # Its log file is under the read-only home; an empty path turns it off.
            export PLEXAPI_LOG_PATH=
          '';

          # OmniRoute's loopback OpenAI-compatible endpoint, as in honcho.nix.
          omnirouteUrl = "http://127.0.0.1:20128/v1";
          # Home Manager agenix decrypts into XDG_RUNTIME_DIR/agenix.d/<gen>/
          # and exposes each secret through the age.secretsDir symlinked
          # directory (modules/security/secrets.nix). The leaf file at
          # config.age.secrets.<name>.path is a regular 0400 file owned by
          # this user, so the CLI's O_NOFOLLOW open (which only rejects a
          # symlinked final component) works without a credential copy or
          # LoadCredential indirection, and the key value never enters argv,
          # the environment or the store.
          enrichKeyFile = config.age.secrets.enrich-omniroute.path;
          # The CLI defaults carry the settled policy: a ten-minute quiet
          # period, at most sixteen entries per pass, a thirty-second model
          # timeout per entry.
          runEnrich = pkgs.writeShellScript "commonplace-enrich" ''
            ${pythonEnvironment}
            exec ${enrichPython}/bin/python3 -B -s -E -m commonplace enrich run \
              --vault ${lib.escapeShellArg vault} \
              --state "$STATE_DIRECTORY/enrich.db" \
              --plan-socket ${lib.escapeShellArg planSocket} \
              --omniroute-url ${lib.escapeShellArg omnirouteUrl} \
              --model Subagent \
              --api-key-file ${lib.escapeShellArg enrichKeyFile} \
              --write-context \
              --timezone America/New_York \
              --ha-url https://ha.finnrut.is \
              --ha-token-file ${lib.escapeShellArg config.age.secrets.enrich-homeassistant.path} \
              --ha-person person.finn \
              --ha-geocoded sensor.nougat_geocoded_location \
              --ha-activity sensor.nougat_activity \
              --ha-focus binary_sensor.nougat_focus \
              --ha-focus-name sensor.nougat_focus_name \
              --ha-weather weather.openweathermap \
              --geocode-url https://nominatim.openstreetmap.org \
              --plex-server alexandria \
              --lastfm-user Tunnelmaker \
              --beets-library ${lib.escapeShellArg beetsLibrary}
          '';
        in
        {
          age.secrets = {
            enrich-omniroute.file = enrichSecretFile;
            # The worker only sends GET requests with this shared token.
            enrich-homeassistant.file = "${inputs.secrets}/iot/homeassistant-token.age";
          };

          # The sandbox can only open Places for writing if it already exists.
          # No mode is given, so an existing folder keeps its permissions.
          systemd.user.tmpfiles.rules = [ "d ${vault}/Places - - - - -" ];

          # One bounded pass on a timer: topic tags for settled Writing
          # entries plus capture-time schedule context, both owned by this
          # worker and reconciled through the intent journal in its state
          # database. Plan and model outages degrade to per-source failures.
          systemd.user.services.commonplace-enrich = {
            Unit.Description = "Enrich private Commonplace Writing entries with topic tags and schedule context";
            # Best-effort ordering only: agenix.service is a oneshot without
            # RemainAfterExit, and a start before the key exists fails
            # content-free and is retried on the next tick.
            Unit.After = [ "agenix.service" ];
            Service = {
              Type = "oneshot";
              WorkingDirectory = checkout;
              ExecStart = toString runEnrich;
              # Worst case is sixteen entries at the thirty-second model
              # timeout each: eight minutes of model time alone. Keep four
              # more for the scan, the per-entry re-reads and the guarded
              # writes before systemd kills the whole cgroup.
              TimeoutStartSec = "12m";
              TimeoutStartFailureMode = "kill";
              KillMode = "control-group";
              StateDirectory = "commonplace-enrich";
              StateDirectoryMode = "0700";
              NoNewPrivileges = true;
              # A user-manager PrivateUsers mapping keeps this user's own
              # uid/gid identity (systemd maps root and the unit's own user
              # to themselves and everything else to nobody), so the worker's
              # effective-UID ownership checks and its O_DIRECTORY|O_NOFOLLOW
              # walk from / still see the vault as this user owns it.
              PrivateUsers = true;
              # The state directory stays writable, and the vault's Writing
              # and Places trees are the only other writable paths. In
              # Writing the worker writes a hidden temporary file beside a
              # note and renames it over the original. In Places it only
              # creates notes for new Home Assistant zones and never edits
              # an existing one.
              ProtectSystem = "strict";
              # Strict alone leaves the separate /home mount writable in this
              # user manager (checked on Link), so make it read-only explicitly.
              ProtectHome = "read-only";
              ReadWritePaths = [
                "${vault}/Writing"
                # Optional, so a missing folder cannot stop tagging.
                "-${vault}/Places"
              ];
              # AF_UNIX reaches the CommuteCompass plan socket; the model
              # endpoint is loopback HTTP.
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
                "AF_INET6"
              ];
              UMask = "0077";
              # stdout is the JSON count report and stderr is content-free,
              # so keep both in the journal for diagnosis; the context and
              # music workers discard theirs instead.
              StandardOutput = "journal";
              StandardError = "journal";
            };
          };

          systemd.user.timers.commonplace-enrich = {
            Unit.Description = "Run one bounded Commonplace enrichment pass on login and every two minutes";
            Timer = {
              OnStartupSec = "1m";
              OnUnitActiveSec = "2m";
              AccuracySec = "1s";
            };
            # A slow pass can outlast the interval; systemd does not start a
            # unit that is still active, so passes never overlap.
            Install.WantedBy = [ "timers.target" ];
          };
        };
    };
}

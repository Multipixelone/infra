{
  config,
  inputs,
  ...
}:
let
  inherit (config.flake.meta.owner) username;
  notebook = config.commonplace.notebook;
  # Gate the whole worker on its pinned secret, as modules/link/honcho.nix
  # gates Honcho: until commonplace/enrich-omniroute.age lands in nix-secrets,
  # this module contributes nothing and Link keeps exactly today's
  # configuration. The context and music workers stay in commonplace.nix.
  enrichSecretFile = "${inputs.secrets}/commonplace/enrich-omniroute.age";
  enrichEnabled = builtins.pathExists enrichSecretFile;
in
{
  configurations.nixos.link.module =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      hm = config.home-manager.users.${username};
      home = hm.home.homeDirectory;
      # Runtime paths only: never copy the checkout or vault into the store.
      vault = "${home}/Documents/commonplace";
      checkout = "${vault}/.commonplace";
      state = "${home}/.local/state/commonplace-enrich";
      manager = "user@1000.service";
      planSocket = config.services.commutecompass.today.socketPath;

      # The one Beets library the music worker also reads, wired exactly
      # as its --database argument: modules/media/beets.nix owns the path
      # (Link's ~/.config/beets/library.db). Opened mode=ro for MusicBrainz
      # IDs, so ProtectHome=read-only below is all the access it needs.
      beetsLibrary = hm.programs.beets.settings.library;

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
        export XDG_CACHE_HOME=${lib.escapeShellArg hm.xdg.cacheHome}
        export PLEXAPI_CONFIG_PATH=${lib.escapeShellArg hm.age.secrets.plexapi.path}
        # Its log file is under the read-only home; an empty path turns it off.
        export PLEXAPI_LOG_PATH=
      '';

      # OmniRoute's loopback OpenAI-compatible endpoint, as in honcho.nix.
      omnirouteUrl = "http://127.0.0.1:20128/v1";
      # Home Manager agenix decrypts into XDG_RUNTIME_DIR/agenix.d/<gen>/
      # and exposes each secret through the age.secretsDir symlinked
      # directory (modules/security/secrets.nix). The leaf file at
      # hm.age.secrets.<name>.path is a regular 0400 file owned by
      # this user, so the CLI's O_NOFOLLOW open (which only rejects a
      # symlinked final component) works without a credential copy or
      # LoadCredential indirection, and the key value never enters argv,
      # the environment or the store.
      enrichKeyFile = hm.age.secrets.enrich-omniroute.path;
      # The CLI defaults carry the settled policy: a ten-minute quiet
      # period, at most sixteen entries per pass, a thirty-second model
      # timeout per entry.
      runEnrich = pkgs.writeShellScript "commonplace-enrich" ''
        set -eu
        ${pythonEnvironment}
        set --
        ${lib.optionalString notebook.active ''
          publisher_uid=$(${pkgs.python3}/bin/python3 -I -B -c 'import pwd; print(pwd.getpwnam("${notebook.runtime.publisher}").pw_uid)')
          desktop_gid=$(${pkgs.python3}/bin/python3 -I -B -c 'import grp; print(grp.getgrnam("${notebook.runtime.desktop}").gr_gid)')
          set -- --publisher-uid "$publisher_uid" --desktop-gid "$desktop_gid"
        ''}
        exec ${enrichPython}/bin/python3 -B -s -E -m commonplace enrich run \
          --vault ${lib.escapeShellArg vault} \
          --state ${lib.escapeShellArg "${state}/enrich.db"} "$@" \
          --plan-socket ${lib.escapeShellArg planSocket} \
          --omniroute-url ${lib.escapeShellArg omnirouteUrl} \
          --model Subagent \
          --api-key-file ${lib.escapeShellArg enrichKeyFile} \
          --write-context \
          --timezone America/New_York \
          --ha-url https://ha.finnrut.is \
          --ha-token-file ${lib.escapeShellArg hm.age.secrets.enrich-homeassistant.path} \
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
    lib.mkIf enrichEnabled {
      assertions = [
        {
          assertion = config.services.commutecompass.today.enable;
          message = "Commonplace enrich requires services.commutecompass.today.enable.";
        }
      ];

      home-manager.users.${username} = {
        age.secrets = {
          enrich-omniroute.file = enrichSecretFile;
          # The worker only sends GET requests with this shared token.
          enrich-homeassistant.file = "${inputs.secrets}/iot/homeassistant-token.age";
        };

        # The sandbox can only open Places for writing if it already exists.
        # No mode is given, so an existing folder keeps its permissions.
        systemd.user.tmpfiles.rules = [
          "d ${vault}/Places - - - - -"
          "d ${state} 0700 - - - -"
        ];
      };

      # Use the system manager's mount sandbox without remapping the
      # publisher and desktop identities. Requisite never starts a login.
      systemd.services.commonplace-enrich = {
        description = "Enrich private Commonplace Writing entries with topic tags and schedule context";
        after = [ manager ];
        partOf = [ manager ];
        unitConfig.Requisite = manager;
        environment = {
          HOME = home;
          XDG_RUNTIME_DIR = "/run/user/1000";
        };
        serviceConfig = {
          User = username;
          SupplementaryGroups = lib.mkIf notebook.active [ notebook.runtime.desktop ];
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
          NoNewPrivileges = true;
          # The state directory stays writable, and the vault's Writing
          # and Places trees are the only other writable paths. In
          # Writing the worker writes a hidden temporary file beside a
          # note and renames it over the original. In Places it only
          # creates notes for new Home Assistant zones and never edits
          # an existing one.
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          ReadWritePaths = [
            state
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

      # Home Manager provisions credentials in the user manager. A missing
      # key fails closed and is retried on the next tick.
      systemd.timers.commonplace-enrich = {
        description = "Run one bounded Commonplace enrichment pass on login and every two minutes";
        wantedBy = [ manager ];
        after = [ manager ];
        partOf = [ manager ];
        # The user manager starts after basic.target. Do not also order this
        # timer before timers.target (and therefore before basic.target).
        unitConfig = {
          DefaultDependencies = false;
          Requisite = manager;
        };
        conflicts = [ "shutdown.target" ];
        before = [ "shutdown.target" ];
        timerConfig = {
          OnActiveSec = "1m";
          OnUnitActiveSec = "2m";
          AccuracySec = "1s";
        };
      };
    };
}

{ config, lib, ... }:
let
  inherit (config.flake.meta.owner) username;
  # Flake-level, so one switch gates both the publication registry entry and
  # Link's unit. While false, neither the generated inventory nor Link changes.
  enabled = config.commonplace.privateApi.enable;
  inherit (config.commonplace.privateApi) wake;
  wakeGroup = "commutecompass-wake";
  wakeDir = "/run/${wakeGroup}";
  wakeSocket = "${wakeDir}/wake.sock";
  # The push service's own module grants the socket group and ordering.
  inherit (config.commonplace) notebook push;
  name = "commonplace-private-api";
  port = 8743;
in
{
  options.commonplace.privateApi.enable = lib.mkEnableOption ''
    the Commonplace Private API v1 on Link: a loopback-only HTTP backend on
    port ${toString port}, published privately as commonplace.nyc.finnrut.is
    through Link's generated nginx (trusted LAN and VPN clients only)
  '';

  options.commonplace.privateApi.wake = {
    enable = lib.mkEnableOption "private wake delivery through a wake-capable CommuteCompass alarm daemon";
    grantsPath = lib.mkOption {
      type = lib.types.strMatching "/var/lib/${name}/wake-[a-zA-Z0-9_-]+[.]json";
      default = "/var/lib/${name}/wake-grants.json";
      description = ''
        Runtime-only grants JSON in the gateway's private state directory.
        Provision a separate regular file owned by ${name}, mode 0400 or 0600,
        before enabling wake. Never put installation IDs or grants in Nix.
        The gateway reads this file at startup, not on each request.
      '';
    };
  };

  config = {
    commonplace.privateApi.enable = true;
    # Phone wake delivery: dedicated daemon socket, wake group and gateway
    # grants wiring. The grants file itself is runtime-only (never in Nix).
    commonplace.privateApi.wake.enable = true;

    servicePublication.applications = lib.mkIf enabled {
      commonplace = {
        site = "nyc";
        # Private only: no public hostname, Access application or Tunnel route.
        public = false;
        homepage.enable = false;
        # Bearer tokens and private schedule data cross this vhost. Keep request
        # lines, headers and upstream error context out of nginx logs; the
        # inventory projection drops this, so registry.json is unaffected.
        nginx.extraConfig = ''
          access_log off;
          error_log /dev/null emerg;
          log_not_found off;
          log_subrequest off;
        '';
        routes.root = {
          backend = {
            host = "link";
            scheme = "http";
            inherit port;
          };
          # Same host as the backend, so the proxy dials 127.0.0.1 and no
          # backend firewall opening is generated.
          proxy.host = "link";
          health = {
            # Unauthenticated requests must be rejected by the origin.
            path = "/v1/capabilities";
            expectedStatuses = [ 401 ];
            timeoutSeconds = 8;
          };
        };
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
        commute = config.services.commutecompass;
        readerGroup = "commutecompass-today-readers";

        # Runtime paths only, as in modules/link/commonplace.nix: the checkout is
        # never copied into the store. The service sees only these two
        # directories, read-only, below its own runtime directory.
        checkout = "${config.users.users.${username}.home}/Documents/commonplace/.commonplace";
        runtimeDir = "/run/${name}";
        sourceRoot = "${runtimeDir}/src";
        stateDir = "/var/lib/${name}";

        home = config.home-manager.users.${username};
        beets = home.programs.beets.settings;
        albums = "commonplace-albums";
        albumsSocket = "/run/${albums}/search.sock";
        albumsSource = "/run/${albums}/src";

        dependencies = ps: [
          ps.jsonschema
          ps.referencing
          ps.rfc3339-validator
        ];
        python = pkgs.python3.withPackages dependencies;
        # System UIDs are allocated on Link, not known at evaluation time.
        notebookGateway = pkgs.writeShellScript "commonplace-notebook-gateway" ''
          set -eu
          publisher_uid=$(${pkgs.coreutils}/bin/id -u ${notebook.runtime.publisher})
          exec ${python}/bin/python3 "$@" --notebook-publisher-uid "$publisher_uid"
        '';
        albumsPython = pkgs.python3.withPackages (
          ps:
          dependencies ps
          ++ [
            ps.pillow
            ps.plexapi
          ]
        );
      in
      {
        config = lib.mkIf enabled {
          assertions = [
            {
              assertion = commute.enable && commute.today.enable;
              message = "Commonplace Private API requires services.commutecompass.today.enable.";
            }
            {
              assertion = !wake.enable || commute.alarm.enable;
              message = "Commonplace wake delivery requires services.commutecompass.alarm.enable.";
            }
          ];

          # Unit-only membership: neither Today readers nor the album helper's
          # primary group should grant access to wake commands.
          users.groups.${wakeGroup} = lib.mkIf wake.enable { };
          # Setgid makes the socket inherit the wake group at bind time;
          # the alarm daemon's syscall filter blocks chown.
          systemd.tmpfiles.rules = lib.mkIf wake.enable [
            "d ${wakeDir} 2710 ${commute.user} ${wakeGroup} -"
          ];
          systemd.services.commutecompass-alarm = lib.mkIf wake.enable {
            environment = {
              COMMUTECOMPASS_WAKE_SOCKET = wakeSocket;
              COMMUTECOMPASS_WAKE_PEER = name;
              COMMUTECOMPASS_WAKE_GROUP = wakeGroup;
            };
            serviceConfig = {
              SupplementaryGroups = [ wakeGroup ];
              ReadWritePaths = [ wakeDir ];
            };
          };

          users.users.${name} = {
            isSystemUser = true;
            group = name;
            description = "Commonplace Private API";
          };
          users.groups.${name} = { };

          # Dedicated socket reader group: the Today service keeps tunnel as the
          # socket owner (0660, directory 0710) and grants only this group, not
          # `users`, connect access. No members: the API gets it per unit below.
          users.groups.${readerGroup} = { };
          services.commutecompass.today.readerGroup = readerGroup;

          # The producer CLI supports persistence but its module does not yet
          # expose the flag. Keep the revision counter separate from API state.
          systemd.services.commutecompass-today.serviceConfig = {
            StateDirectory = "commutecompass-today";
            StateDirectoryMode = "0700";
            ExecStart = lib.mkForce (
              lib.escapeShellArgs [
                "${commute.package}/bin/commutecompass-today"
                "--config"
                "/etc/commutecompass/config.toml"
                "--socket-path"
                commute.today.socketPath
                "--reader-group"
                commute.today.readerGroup
                "--revision-state"
                "/var/lib/commutecompass-today/revision.json"
              ]
            );
          };

          systemd.services.${albums} = {
            description = "Commonplace album search for the Private API";
            after = [ "network.target" ];
            environment.PLEXAPI_LOG_PATH = "";
            serviceConfig = {
              Type = "exec";
              User = username;
              Group = name;
              RuntimeDirectory = albums;
              RuntimeDirectoryMode = "0750";
              UMask = "0077";
              # The lingering user's agenix activation can finish after boot.
              Restart = "on-failure";
              RestartSec = "30s";
              TimeoutStopSec = "25s";
              StandardOutput = "null";
              StandardError = "null";
              LimitCORE = 0;

              # Link's HM path is absolute (~/.secrets/plexapi). PID 1 reads it
              # before hiding home and /run/user. Restart after secret rotation
              # to refresh both the credential snapshot and cached Plex session.
              LoadCredential = "plexapi:${home.age.secrets.plexapi.path}";
              Environment = "PLEXAPI_CONFIG_PATH=%d/plexapi";
              ProtectHome = "tmpfs";
              BindReadOnlyPaths = [
                "${checkout}/commonplace:${albumsSource}/commonplace"
                "${checkout}/contracts:${albumsSource}/contracts"
                # Keep live replacements, locks and SQLite sidecars visible.
                (dirOf beets.library)
              ];
              ReadOnlyPaths = [ beets.directory ];
              InaccessiblePaths = [
                "-/run/agenix.d"
                "-/run/keys"
                "-/etc/commutecompass"
                "-${commute.dataDir}"
                "-${stateDir}"
                "-${runtimeDir}"
                # The helper shares the alarm daemon's UID on Link.
              ]
              ++ lib.optional wake.enable "-${wakeDir}";
              WorkingDirectory = albumsSource;
              ExecStart = lib.escapeShellArgs [
                "${albumsPython}/bin/python3"
                "-B"
                "-s"
                "-E"
                "-m"
                "commonplace.private_api.albums_helper"
                "--socket"
                albumsSocket
                "--peer-group"
                name
                "--beets-database"
                beets.library
                "--music-root"
                beets.directory
                "--plex-server"
                "alexandria"
              ];

              # Plex requires outbound IP; the only listener is the Unix socket.
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
                "AF_INET6"
              ];
              SocketBindDeny = "any";
              NoNewPrivileges = true;
              CapabilityBoundingSet = [ "" ];
              AmbientCapabilities = [ "" ];
              ProtectSystem = "strict";
              PrivateTmp = true;
              PrivateDevices = true;
              PrivateIPC = true;
              ProtectProc = "invisible";
              ProcSubset = "pid";
              ProtectClock = true;
              ProtectHostname = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectKernelLogs = true;
              ProtectControlGroups = true;
              RestrictNamespaces = true;
              RestrictRealtime = true;
              RestrictSUIDSGID = true;
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [
                "@system-service"
                "~@privileged @resources"
              ];
              MemoryMax = "512M";
              TasksMax = 32;
            };
          };

          systemd.services.${name} = {
            description = "Commonplace Private API v1 (loopback backend for private publication)";
            wantedBy = [ "multi-user.target" ];
            # Upstream unavailability is tolerated and retried every 30 seconds.
            wants = [
              "commutecompass-today.service"
              "${albums}.service"
            ];
            after = [
              "network.target"
              "commutecompass-today.service"
            ];
            before = [ "nginx.service" ];
            startLimitIntervalSec = 300;
            startLimitBurst = 5;

            environment.PYTHONTZPATH = "${pkgs.tzdata}/share/zoneinfo";

            serviceConfig = {
              Type = "exec";
              User = name;
              Group = name;
              SupplementaryGroups = [ readerGroup ] ++ lib.optional wake.enable wakeGroup;
              Restart = "on-failure";
              RestartSec = "10s";
              TimeoutStopSec = "10s";

              # The program requires an owned 0700 state directory.
              StateDirectory = name;
              StateDirectoryMode = "0700";
              RuntimeDirectory = name;
              RuntimeDirectoryMode = "0700";
              UMask = "0077";

              # Hide every home directory, then expose only the code and contracts.
              # Sources resolve on the host as root, so /home/tunnel's 0700 does not
              # matter; the service user then needs only o+rx/o+r on the bound trees.
              ProtectHome = "tmpfs";
              BindReadOnlyPaths = [
                "${checkout}/commonplace:${sourceRoot}/commonplace"
                "${checkout}/contracts:${sourceRoot}/contracts"
              ];
              # `-m` puts the working directory first on sys.path; -E/-s ignore
              # PYTHON* variables and user site-packages, -B writes no bytecode.
              WorkingDirectory = sourceRoot;
              ExecStart = lib.escapeShellArgs (
                [
                  (if notebook.active then notebookGateway else "${python}/bin/python3")
                  "-B"
                  "-s"
                  "-E"
                  "-m"
                  "commonplace.private_api"
                  "--behind-local-proxy"
                  "--port"
                  (toString port)
                  "--state-dir"
                  stateDir
                  "--socket-path"
                  commute.today.socketPath
                  "--albums-socket"
                  albumsSocket
                ]
                ++ lib.optionals push.enable [
                  "--push-socket"
                  push.socketPath
                ]
                ++ lib.optionals wake.enable [
                  "--wake-socket"
                  wakeSocket
                  "--wake-grants"
                  wake.grantsPath
                ]
                ++ lib.optionals (notebook.destination != null) [
                  "--notebook-destination"
                  notebook.destination
                ]
                ++ lib.optionals notebook.active [
                  "--notebook-socket"
                  notebook.runtime.intakeSocket
                  "--notebook-authority-socket"
                  notebook.runtime.decisionSocket
                ]
              );

              # Keep secrets and CommuteCompass config/state out of view (/run/agenix
              # is a symlink into /run/agenix.d). The Today socket directory stays visible.
              InaccessiblePaths = [
                "-/run/agenix.d"
                "-/run/keys"
                "-/etc/commutecompass"
                "-${commute.dataDir}"
              ];

              # Loopback only: nginx on Link is the sole client. AF_UNIX (Today
              # socket) is unaffected by the IP and interface restrictions.
              RestrictNetworkInterfaces = "lo";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_UNIX"
              ];

              NoNewPrivileges = true;
              CapabilityBoundingSet = [ "" ];
              AmbientCapabilities = [ "" ];
              ProtectSystem = "strict";
              PrivateTmp = true;
              PrivateDevices = true;
              PrivateIPC = true;
              ProtectProc = "invisible";
              ProcSubset = "pid";
              ProtectClock = true;
              ProtectHostname = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectKernelLogs = true;
              ProtectControlGroups = true;
              RestrictNamespaces = true;
              RestrictRealtime = true;
              RestrictSUIDSGID = true;
              RemoveIPC = true;
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [
                "@system-service"
                "~@privileged @resources"
              ]
              # rpc._listener calls chown(dir_fd=..., follow_symlinks=False)
              # even when setgid already gave the socket the intended group.
              ++ lib.optional notebook.active "fchownat";
              MemoryMax = "256M";
              TasksMax = 32;
            };
          };
        };
      };
  };
}

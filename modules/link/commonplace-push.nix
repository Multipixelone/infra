{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.flake.meta.owner) username;
  # Flake-level, like commonplace.privateApi.enable. While false this module
  # contributes nothing and the Private API unit keeps its existing arguments.
  cfg = config.commonplace.push;
  privateApiEnabled = config.commonplace.privateApi.enable;
  name = "commonplace-push";
  apiName = "commonplace-private-api";
  # Connect access to the push socket. No members: the Private API gets it per
  # unit below, as it does for the Today socket.
  clientGroup = "commonplace-push-clients";
  runtimeDir = "/run/${name}";

  # Raw .p8 PEM, encrypted.
  keyAgeFile = "${inputs.secrets}/commonplace/apns-key.age";
  # Non-credential identifiers (team_id, key_id, bundle_id). They stay in the
  # private repo and the store; never write their values in this public one.
  identifiersFile = "${inputs.secrets}/commonplace/apns.json";
in
{
  options.commonplace.push = {
    enable = lib.mkEnableOption ''
      Commonplace push on Link: sends Apple push notifications telling the
      iPhone widget to reload. Requires the Private API, and a Commonplace
      checkout on Link that already has `commonplace.push` and the Private
      API's `--push-socket` flag
    '';

    environment = lib.mkOption {
      type = lib.types.enum [
        "sandbox"
        "production"
      ];
      default = "sandbox";
      description = ''
        APNs environment. Apps installed from Xcode get sandbox device tokens;
        TestFlight and App Store builds need production.
      '';
    };

    socketPath = lib.mkOption {
      type = lib.types.str;
      default = "${runtimeDir}/push.sock";
      readOnly = true;
      internal = true;
      description = "Unix socket on which the push service accepts Private API requests.";
    };
  };

  config = {
    # On by default, like commonplace.privateApi.enable: the gateway forwards
    # registrations and schedule-change signals, and the service unit exists.
    # It needs the pinned secrets and a Link checkout containing commonplace.push;
    # reads stay available when the push service itself is down.
    commonplace.push.enable = true;

    configurations.nixos.link.module =
      { config, pkgs, ... }:
      let
        # The same runtime checkout and read-only view as the Private API.
        checkout = "${config.users.users.${username}.home}/Documents/commonplace/.commonplace";
        sourceRoot = "${runtimeDir}/src";
        credential = "apns-key";

        python = pkgs.python3.withPackages (
          ps:
          [
            ps.httpx
            ps.pyjwt
            ps.jsonschema
          ]
          ++ ps.httpx.optional-dependencies.http2
          ++ ps.pyjwt.optional-dependencies.crypto
          ++ ps.jsonschema.optional-dependencies.format
        );
      in
      lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = privateApiEnabled;
            message = "commonplace.push.enable requires commonplace.privateApi.enable.";
          }
          {
            assertion = builtins.pathExists keyAgeFile;
            message = "commonplace.push.enable requires commonplace/apns-key.age in the pinned nix-secrets; provision it and update the pin before enabling.";
          }
          {
            assertion = builtins.pathExists identifiersFile;
            message = "commonplace.push.enable requires commonplace/apns.json in the pinned nix-secrets; provision it and update the pin before enabling.";
          }
        ];

        users.users.${name} = {
          isSystemUser = true;
          group = name;
          description = "Commonplace push";
        };
        users.groups.${name} = { };
        users.groups.${clientGroup} = { };

        # Root-only: systemd reads it for LoadCredential, the service never does.
        age.secrets.commonplace-apns-key = {
          file = keyAgeFile;
          owner = "root";
          group = "root";
          mode = "0400";
        };

        # Ordering only: the API must start and serve when push is down. Its
        # --push-socket argument is added in commonplace-private-api.nix.
        systemd.services.${apiName} = lib.mkIf privateApiEnabled {
          after = [ "${name}.service" ];
          serviceConfig.SupplementaryGroups = [ clientGroup ];
        };

        systemd.services.${name} = {
          description = "Commonplace push (APNs widget reloads)";
          wantedBy = [ "multi-user.target" ];
          # Not network-online.target: the Private API and nginx are ordered after
          # this unit and would wait for it too. The program must retry instead.
          after = [ "network.target" ];
          startLimitIntervalSec = 300;
          startLimitBurst = 5;

          # Public roots only, independent of any CA added to the host bundle.
          environment.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";

          serviceConfig = {
            Type = "exec";
            User = name;
            # The program has no group flag, so the unit's group and umask are what
            # give the socket to the client group: directory 0710, socket 0770.
            # State stays private through its 0700 directory. The program must not
            # tighten the socket's mode, and should create token files 0600.
            Group = clientGroup;
            UMask = "0007";
            RuntimeDirectory = name;
            RuntimeDirectoryMode = "0710";
            StateDirectory = name;
            StateDirectoryMode = "0700";

            Restart = "on-failure";
            RestartSec = "10s";
            TimeoutStopSec = "10s";

            LoadCredential = [ "${credential}:${config.age.secrets.commonplace-apns-key.path}" ];

            ProtectHome = "tmpfs";
            BindReadOnlyPaths = [
              "${checkout}/commonplace:${sourceRoot}/commonplace"
              "${checkout}/contracts:${sourceRoot}/contracts"
            ];
            WorkingDirectory = sourceRoot;
            # REQUIREMENT for the program: output goes to the journal, so never log
            # device tokens (including inside APNs request URLs, which httpx
            # logs at INFO), provider JWTs, the key or request bodies.
            #
            # The identifiers path changes with every nix-secrets pin, so a rotated
            # key also restarts the unit and reloads the credential.
            ExecStart = lib.escapeShellArgs [
              "${python}/bin/python3"
              "-B"
              "-s"
              "-E"
              "-m"
              "commonplace.push"
              "--state-dir"
              "/var/lib/${name}"
              "--socket-path"
              cfg.socketPath
              "--key-file"
              "%d/${credential}"
              "--config-file"
              identifiersFile
              "--environment"
              cfg.environment
            ];

            # systemd has already copied the key to the credentials directory, so
            # the service needs no view of agenix or of CommuteCompass.
            InaccessiblePaths = [
              "-/run/agenix.d"
              "-/run/keys"
              "-/etc/commutecompass"
              "-${config.services.commutecompass.dataDir}"
            ];

            # Outbound only to Apple's 17.0.0.0/8, which Apple documents for APNs.
            # Names resolve through nscd's socket or Link's own resolver, both
            # local, so loopback is the only other destination. No IPv6: the APNs
            # range above is IPv4.
            IPAddressDeny = "any";
            IPAddressAllow = [
              "localhost"
              "17.0.0.0/8"
            ];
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
            ];
            MemoryMax = "256M";
            TasksMax = 32;
          };
        };
      };
  };
}

{ config, lib, ... }:
let
  inherit (config.flake.meta.owner) username;
  cfg = config.commonplace.notebook;
  privateApiEnabled = config.commonplace.privateApi.enable;
  gateway = "commonplace-private-api";
  publisher = "commonplace-notebook";
  desktop = "${publisher}-desktop";
  rpc = "${publisher}-rpc";
  intake = "/run/${publisher}-intake";
  decision = "/run/${publisher}-decision";
  exportDir = "/run/${publisher}-ocr";
  exportSocket = "${exportDir}/export.sock";
  state = "/home/.commonplace-link";
  identifier = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{32}");
in
{
  options.commonplace.notebook = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run Link's notebook publisher once both IDs are configured. Disable
        with the destination retained for authority-only rollback.
      '';
    };
    destination = lib.mkOption {
      type = identifier;
      default = null;
      description = ''
        Durable opaque notebook destination, never a path. Setting this alone
        prepares service identities and private state directories and enables
        gateway authority management. It does not initialize or grant access.
      '';
    };
    ledgerId = lib.mkOption {
      type = identifier;
      default = null;
      description = ''
        Expected ledger ID from one-time offline initialization. Configure
        only after binding; never derive it from the database at startup.
      '';
    };
    active = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      default = cfg.enable && cfg.destination != null && cfg.ledgerId != null;
      description = "Whether Link is configured for both notebook sockets and publication.";
    };
    runtime = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      internal = true;
      readOnly = true;
      default = {
        inherit publisher desktop;
        intakeSocket = "${intake}/intake.sock";
        decisionSocket = "${decision}/decision.sock";
      };
    };
  };

  # Pin the live destination and its offline-bound ledger independently of state.
  config.commonplace.notebook = {
    destination = "d326c792068e47e8b9d0c8cc824d3650";
    ledgerId = "e462524241db18fb03b76e8174ddb4c4";
  };

  config.configurations.nixos.link.module =
    { config, pkgs, ... }:
    let
      home = config.users.users.${username}.home;
      vault = "${home}/Documents/commonplace";
      ocrState = "${home}/.local/state/commonplace-ocr";
      models = "/media/Data/ollama-trial.2ohKYWML/models";
      daemon = "commonplace-ocr-ollama";
      runtime = "user-runtime-dir@1000.service";
      ocrUnit = {
        ConditionPathExists = [
          "${ocrState}.ids"
          "${ocrState}.attest"
        ];
        ConditionPathIsMountPoint = "/media/Data";
        RequiresMountsFor = [
          "/media/Data"
          home
        ];
      };
      ocrService = {
        Type = "exec";
        User = username;
        Slice = "commonplace-ocr.slice";
        PrivateNetwork = true;
        ReadOnlyPaths = [ models ];
        NoNewPrivileges = true;
        UMask = "0077";
        LimitCORE = 0;
        StandardOutput = "null";
        StandardError = "null";
        Restart = "on-failure";
        RestartSec = "60s";
      };
      pythonPackages = ps: [
        ps.jsonschema
        ps.referencing
        ps.rfc3339-validator
        ps.pyyaml
        ps.tzdata
      ];
      python = pkgs.python3.withPackages pythonPackages;
      ocrPython = pkgs.python3.withPackages (ps: pythonPackages ps ++ [ ps.pillow ]);
      serve = pkgs.writeShellScript "commonplace-notebook-serve" ''
        set -eu
        gateway_uid=$(${pkgs.coreutils}/bin/id -u ${gateway})
        desktop_gid=$(${python}/bin/python3 -I -B -c 'import grp; print(grp.getgrnam("${desktop}").gr_gid)')
        # A failed desktop lookup must not prevent intake or publication.
        set --
        if desktop_uid=$(${pkgs.coreutils}/bin/id -u ${lib.escapeShellArg username}); then
          set -- --ocr-socket ${exportSocket} --ocr-uid "$desktop_uid"
        fi
        exec ${python}/bin/python3 -B -s -E -m commonplace.notebook serve "$@" \
          --state-dir ${state}/intake --output-state ${state}/output \
          --destination ${cfg.destination} --ledger-id ${cfg.ledgerId} \
          --vault ${lib.escapeShellArg vault} --desktop-gid "$desktop_gid" \
          --socket ${cfg.runtime.intakeSocket} --decision-socket ${cfg.runtime.decisionSocket} \
          --gateway-uid "$gateway_uid"
      '';
      # Keep private IDs out of the store, unit environment and process list.
      # Run the existing CLI in-process from the same checkout as publication.
      ocr = pkgs.writeText "commonplace-ocr-launch.py" ''
        import grp, os, pwd, re, runpy, stat, sys

        def private(path):
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, 'rb') as stream:
                info = os.fstat(fd)
                if (info.st_uid != os.geteuid() or info.st_nlink != 1
                        or info.st_mode != stat.S_IFREG | 0o600 or info.st_size > 65536):
                    raise ValueError
                return stream.read().decode('ascii').splitlines()

        try:
            if grp.getgrnam('${desktop}').gr_gid not in os.getgroups():
                raise ValueError
            state = '${ocrState}'
            queue, handoff = private(state + '.ids')
            installations = private(state + '.attest')
            if (not re.fullmatch('queue_id=[0-9a-f]{64}', queue)
                    or not re.fullmatch('handoff_id=[0-9a-f]{64}', handoff)
                    or not installations or not all(re.fullmatch('inst-[0-9a-f]{32}', i) for i in installations)):
                raise ValueError
            # Preserve the desktop plugin's socket outside the system service's /run.
            runtime = f'/run/user/{os.geteuid()}'
            directory = runtime + '/commonplace-ocr'
            for path in (runtime, directory):
                if path == directory:
                    try:
                        os.mkdir(path, 0o700)
                    except FileExistsError:
                        pass
                info = os.lstat(path)
                if info.st_uid != os.geteuid() or info.st_mode != stat.S_IFDIR | 0o700:
                    raise ValueError
            sys.argv = [
                'commonplace.ocr', 'serve', '--state-dir', state,
                '--queue-id', queue.split('=')[1], '--handoff-id', handoff.split('=')[1],
                '--sync-root', '${vault}', '--vault', '${vault}',
                '--publisher-socket', '${exportSocket}', '--publisher-uid', str(pwd.getpwnam('${publisher}').pw_uid),
                '--desktop-socket', directory + '/desktop.sock',
                '--desktop-uid', str(os.geteuid()),
                '--enrichment-lock', '${home}/.local/state/commonplace-enrich/enrich.db.lock',
                '--model-sha256', '5d3a868749a403d148ef4fe502f066622cdebaa1054c663ba52865a8d1885724',
            ]
            for installation in installations:
                sys.argv.extend(['--attest', installation])
        except Exception:
            sys.exit('commonplace.ocr: private setup unavailable')
        sys.path.insert(0, os.getcwd())
        runpy.run_module('commonplace.ocr', run_name='__main__')
      '';
    in
    lib.mkIf (cfg.destination != null) {
      assertions = [
        {
          assertion = cfg.active -> pkgs.ollama-rocm.version == "0.40.26";
          message = "Commonplace GLM-OCR requires Ollama 0.40.26.";
        }
        {
          assertion = privateApiEnabled;
          message = "Commonplace notebook authority requires commonplace.privateApi.enable.";
        }
      ];

      # Keep these identities and directories across authority-only rollback.
      # The desktop group is part of the offline binding, not an RPC grant.
      users.users.${publisher} = {
        isSystemUser = true;
        group = publisher;
        extraGroups = [ desktop ];
      };
      users.users.${username}.extraGroups = [ desktop ];
      users.groups.${publisher} = { };
      users.groups.${desktop} = { };
      users.groups.${rpc} = { };
      systemd.tmpfiles.rules = [
        "d ${state} 0700 ${publisher} ${publisher} -"
        "d ${state}/intake 0700 ${publisher} ${publisher} -"
        "d ${state}/output 0700 ${publisher} ${publisher} -"
      ]
      ++ lib.optionals cfg.active [
        # 0710 plus setgid; rpc._listener also explicitly sets group and 0660.
        "d ${intake} 2710 ${publisher} ${rpc} -"
        "d ${decision} 2710 ${gateway} ${rpc} -"
        # Only the export uses the desktop group, never intake or decision.
        "d ${exportDir} 2710 ${publisher} ${desktop} -"
      ];

      systemd.slices.commonplace-ocr = lib.mkIf cfg.active {
        description = "Commonplace handwriting recognition limits";
        sliceConfig = {
          CPUQuota = "100%";
          MemoryMax = "12G";
          MemorySwapMax = 0;
        };
      };

      systemd.services.${daemon} = lib.mkIf cfg.active {
        description = "Private native Ollama for Commonplace handwriting recognition";
        wantedBy = [ "multi-user.target" ];
        unitConfig = ocrUnit;
        environment = {
          HOME = "/run/${daemon}";
          OLLAMA_HOST = "127.0.0.1:11434";
          OLLAMA_MODELS = models;
          OLLAMA_NO_CLOUD = "1";
          OLLAMA_NOPRUNE = "1";
          OLLAMA_DEBUG = "0";
          OLLAMA_NUM_PARALLEL = "1";
          OLLAMA_MAX_LOADED_MODELS = "1";
        };
        serviceConfig = ocrService // {
          ExecStart = "${pkgs.ollama-rocm}/bin/ollama serve";
          RuntimeDirectory = daemon;
          RuntimeDirectoryMode = "0700";
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateTmp = true;
          SupplementaryGroups = [
            "render"
            "video"
          ];
        };
      };

      systemd.services.commonplace-ocr = lib.mkIf cfg.active {
        description = "Commonplace local handwriting recognition";
        # Pull the worker back on every daemon start, including crash recovery.
        wantedBy = [ "${daemon}.service" ];
        bindsTo = [ "${daemon}.service" ];
        partOf = [ "${daemon}.service" ];
        requires = [ runtime ];
        after = [
          "${daemon}.service"
          runtime
        ];
        unitConfig = ocrUnit // {
          JoinsNamespaceOf = "${daemon}.service";
        };
        environment.COMMONPLACE_OCR_MODELS = models;
        serviceConfig = ocrService // {
          WorkingDirectory = "${vault}/.commonplace";
          ExecStart = "${ocrPython}/bin/python3 -I -B ${ocr}";
          TimeoutStopSec = "infinity";
          UnsetEnvironment = "PYTHONPATH NIX_PYTHONPATH NIX_PYTHONPREFIX NIX_PYTHONEXECUTABLE";
        };
      };

      # The users activation step reapplies 0700. Restore only the mask of
      # the exact publisher ACL provisioned during the offline bind. Never
      # create an ACL or unmask a group or an unrelated named principal.
      system.activationScripts.commonplaceNotebookAccess = lib.mkIf cfg.active {
        deps = [ "users" ];
        text = ''
          (
            home=${lib.escapeShellArg config.users.users.${username}.home}
            cd -P "$home" || exit 1
            test "$PWD" = "$home" || exit 1
            test "$(${pkgs.coreutils}/bin/stat -c %U .)" = ${lib.escapeShellArg username} || exit 1
            uid=$(${pkgs.coreutils}/bin/id -u ${publisher}) || exit 1
            acl=$(${pkgs.acl}/bin/getfacl -cpEn .) || exit 1
            expected=$(printf 'user::rwx\nuser:%s:r-x\ngroup::---\nmask::---\nother::---' "$uid")
            if test "$acl" = "$expected"; then
              ${pkgs.acl}/bin/setfacl -n -m m::r-x . || exit 1
            fi
          ) || echo 'Commonplace notebook: could not restore home access' >&2
        '';
      };
      systemd.services.${gateway}.serviceConfig = lib.mkIf cfg.active {
        SupplementaryGroups = [ rpc ];
        ReadWritePaths = [ decision ];
      };

      systemd.services.${publisher} = lib.mkIf cfg.active {
        description = "Commonplace notebook publication";
        wantedBy = [ "multi-user.target" ];
        wants = [ "${gateway}.service" ];
        after = [ "${gateway}.service" ];
        unitConfig.RequiresMountsFor = [
          state
          vault
        ];
        serviceConfig = {
          Type = "exec";
          User = publisher;
          Group = publisher;
          SupplementaryGroups = [ rpc ];
          # Offline bind and serve must see identical host mount IDs. No
          # ProtectHome, PrivateTmp, bind mounts or other mount sandboxing.
          # _linux.directory opens EVERY ancestor O_RDONLY|O_DIRECTORY: the
          # operator must authorize read + search even on the owner's home,
          # Documents and vault, plus checkout reads, Writing tree reads and
          # creation in Writing and Attachments/Notebook. No ACL changes here.
          WorkingDirectory = "${vault}/.commonplace";
          ExecStart = serve;
          UMask = "0077";
          # Type=exec on the gateway does not imply its listener is ready.
          Restart = "on-failure";
          RestartSec = "15s";
          TimeoutStopSec = "infinity";
          StandardOutput = "null";
          LimitCORE = 0;
          NoNewPrivileges = true;
          CapabilityBoundingSet = [ "" ];
          AmbientCapabilities = [ "" ];
          RestrictAddressFamilies = [ "AF_UNIX" ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          SystemCallArchitectures = "native";
        };
      };
    };
}

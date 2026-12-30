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
        inherit publisher;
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
      python = pkgs.python3.withPackages (ps: [
        ps.jsonschema
        ps.referencing
        ps.rfc3339-validator
        ps.pyyaml
        ps.tzdata
      ]);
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
                sys.exit('commonplace.ocr: refresh user manager group membership')
            state = '${ocrState}'
            queue, handoff = private(state + '.ids')
            installations = private(state + '.attest')
            if (not re.fullmatch('queue_id=[0-9a-f]{64}', queue)
                    or not re.fullmatch('handoff_id=[0-9a-f]{64}', handoff)
                    or not installations or not all(re.fullmatch('inst-[0-9a-f]{32}', i) for i in installations)):
                raise ValueError
            sys.argv = [
                'commonplace.ocr', 'serve', '--state-dir', state,
                '--queue-id', queue.split('=')[1], '--handoff-id', handoff.split('=')[1],
                '--sync-root', '${vault}', '--vault', '${vault}',
                '--publisher-socket', '${exportSocket}', '--publisher-uid', str(pwd.getpwnam('${publisher}').pw_uid),
                '--desktop-socket', os.environ['RUNTIME_DIRECTORY'] + '/desktop.sock',
                '--desktop-uid', str(os.geteuid()),
                '--enrichment-lock', os.environ['XDG_STATE_HOME'] + '/commonplace-enrich/enrich.db.lock',
                '--runtime', 'podman',
                '--image', 'sha256:bdd2c7aafe17ed1c6b45a62645f56e6341691fc803779143aca5180e2454a1fd',
                '--model-sha256', '8d4e11866d2c4a4264f049f157857cdf18f6baf33b802588f7a054305d8bd003',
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

      home-manager.users.${username}.systemd.user.services.commonplace-ocr = lib.mkIf cfg.active {
        Unit = {
          Description = "Commonplace local handwriting recognition";
          ConditionPathExists = [
            "${ocrState}.ids"
            "${ocrState}.attest"
          ];
        };
        Install.WantedBy = [ "default.target" ];
        Service = {
          Type = "exec";
          WorkingDirectory = "${vault}/.commonplace";
          ExecStart = "${python}/bin/python3 -I -B ${ocr}";
          RuntimeDirectory = "commonplace-ocr";
          RuntimeDirectoryMode = "0700";
          UMask = "0077";
          LimitCORE = 0;
          StandardOutput = "null";
          Restart = "on-failure";
          RestartSec = "60s";
          TimeoutStopSec = "infinity";
          # Rootless Podman needs the host user namespace, subordinate ID
          # ranges (owner.nix) and privileged newuidmap/newgidmap wrappers.
          Environment = [
            "PATH=${
              lib.makeBinPath [ config.virtualisation.podman.package ]
            }:/run/wrappers/bin:/run/current-system/sw/bin"
            "XDG_RUNTIME_DIR=%t"
            "XDG_STATE_HOME=%S"
            "HOME=%h"
            "USER=%u"
          ];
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

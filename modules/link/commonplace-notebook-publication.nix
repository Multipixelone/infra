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
      vault = "${config.users.users.${username}.home}/Documents/commonplace";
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
        exec ${python}/bin/python3 -B -s -E -m commonplace.notebook serve \
          --state-dir ${state}/intake --output-state ${state}/output \
          --destination ${cfg.destination} --ledger-id ${cfg.ledgerId} \
          --vault ${lib.escapeShellArg vault} --desktop-gid "$desktop_gid" \
          --socket ${cfg.runtime.intakeSocket} --decision-socket ${cfg.runtime.decisionSocket} \
          --gateway-uid "$gateway_uid"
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
      ];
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

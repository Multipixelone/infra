{
  extendModules,
  inputs,
  lib,
  options,
  ...
}:
let
  destination = "0123456789abcdef0123456789abcdef";
  ledgerId = "fedcba9876543210fedcba9876543210";
  rpc = "commonplace-notebook-rpc";
  desktop = "commonplace-notebook-desktop";
  exportDir = "/run/commonplace-notebook-ocr";
  intake = "/run/commonplace-notebook-intake";
  decision = "/run/commonplace-notebook-decision";

  # The switches belong to flake-parts, not to the nested NixOS host.
  defaults = options.commonplace.notebook;
  variant =
    notebook:
    (extendModules {
      modules = [
        {
          commonplace.notebook = lib.mapAttrs (_: lib.mkForce) (
            {
              enable = defaults.enable.default;
              destination = defaults.destination.default;
              ledgerId = defaults.ledgerId.default;
            }
            // notebook
          );
        }
      ];
    }).config;
  check =
    infra: authority: publishing:
    let
      host = infra.flake.nixosConfigurations.link;
      link = host.config;
      ollama = host.pkgs.ollama-rocm;
      inherit (link.systemd) services;
      inherit (infra.flake.meta.owner) username;
      desktopGroups = link.users.users.${username}.extraGroups;
      hm = link.home-manager.users.${username};
      userUnits = hm.systemd.user;
      home = hm.home.homeDirectory;
      vault = "${home}/Documents/commonplace";
      state = "${home}/.local/state/commonplace-enrich";
      enrichEnabled = builtins.pathExists "${inputs.secrets}/commonplace/enrich-omniroute.age";
      enrich = services.commonplace-enrich;
      sandbox = enrich.serviceConfig;
      timer = link.systemd.timers.commonplace-enrich;
      manager = "user@1000.service";
      followsManager =
        unit:
        lib.elem manager unit.after
        && lib.elem manager unit.partOf
        && lib.elem manager (lib.toList unit.unitConfig.Requisite)
        && !(lib.elem manager (unit.wants ++ unit.requires));
      gateway = services.commonplace-private-api.serviceConfig;
      publication = services.commonplace-notebook;
      publisher = publication.serviceConfig;
      worker = services.commonplace-ocr;
      daemon = services.commonplace-ocr-ollama;
      daemonUnit = "commonplace-ocr-ollama.service";
      limits = link.systemd.slices.commonplace-ocr.sliceConfig;
      models = worker.environment.COMMONPLACE_OCR_MODELS;
      isolated =
        unit:
        unit.serviceConfig.User == username
        && unit.serviceConfig.PrivateNetwork
        && unit.serviceConfig.Slice == "commonplace-ocr.slice"
        && unit.unitConfig.ConditionPathIsMountPoint == "/media/Data"
        && lib.elem "/media/Data" (lib.toList unit.unitConfig.RequiresMountsFor)
        && lib.elem models (lib.toList unit.serviceConfig.ReadOnlyPaths);
      notebookFlags = lib.filter (lib.hasPrefix "--notebook-") (lib.splitString " " gateway.ExecStart);
      hasRule = rule: lib.elem rule link.systemd.tmpfiles.rules;
    in
    gateway.ProtectHome == "tmpfs"
    && gateway.ProtectSystem == "strict"
    && gateway.RestrictNetworkInterfaces == "lo"
    && !(lib.elem desktop gateway.SupplementaryGroups)
    && !(lib.elem rpc desktopGroups)
    && (lib.elem desktop desktopGroups) == authority
    && (gateway.ReadWritePaths or [ ]) == lib.optional publishing decision
    && (lib.elem rpc gateway.SupplementaryGroups) == publishing
    && (lib.elem "fchownat" gateway.SystemCallFilter) == publishing
    && (link.users.users ? commonplace-notebook) == authority
    &&
      lib.sort builtins.lessThan notebookFlags == (
        lib.optional publishing "--notebook-authority-socket"
        ++ lib.optional authority "--notebook-destination"
        ++ lib.optional publishing "--notebook-socket"
      )
    && (!authority || lib.hasInfix "--notebook-destination ${destination}" gateway.ExecStart)
    &&
      lib.all
        (
          dir:
          (hasRule "d /home/.commonplace-link/${dir} 0700 commonplace-notebook commonplace-notebook -")
          == authority
        )
        [
          "intake"
          "output"
        ]
    # Initialization and installation grants are offline operator actions.
    &&
      lib.filter (lib.hasPrefix "commonplace-notebook") (lib.attrNames services)
      == lib.optional publishing "commonplace-notebook"
    && (hasRule "d ${intake} 2710 commonplace-notebook ${rpc} -") == publishing
    && (hasRule "d ${decision} 2710 commonplace-private-api ${rpc} -") == publishing
    &&
      lib.filter (lib.hasPrefix "d ${exportDir} ") link.systemd.tmpfiles.rules
      == lib.optional publishing "d ${exportDir} 2710 commonplace-notebook ${desktop} -"
    && !(userUnits.services ? commonplace-enrich)
    && !(userUnits.timers ? commonplace-enrich)
    && (
      !enrichEnabled
      || (
        sandbox.User == username
        && !(sandbox.PrivateUsers or false)
        && (sandbox.SupplementaryGroups or [ ]) == lib.optional publishing desktop
        && sandbox.ProtectSystem == "strict"
        && sandbox.ProtectHome == "read-only"
        && lib.elem "d ${state} 0700 - - - -" userUnits.tmpfiles.rules
        &&
          lib.sort builtins.lessThan sandbox.ReadWritePaths == [
            "-${vault}/Places"
            state
            "${vault}/Writing"
          ]
        && followsManager enrich
        && followsManager timer
        && timer.wantedBy == [ manager ]
        && timer.unitConfig.DefaultDependencies == false
        && lib.elem "shutdown.target" timer.before
        && lib.elem "shutdown.target" timer.conflicts
      )
    )
    && !(userUnits.services ? commonplace-ocr)
    && (services ? commonplace-ocr) == publishing
    && (services ? commonplace-ocr-ollama) == publishing
    && (link.systemd.slices ? commonplace-ocr) == publishing
    && (
      !publishing
      || (
        lib.hasPrefix "/media/Data/" models
        && daemon.environment.OLLAMA_MODELS == models
        && isolated worker
        && isolated daemon
        && daemon.serviceConfig.ProtectHome
        && worker.unitConfig.JoinsNamespaceOf == daemonUnit
        && lib.elem daemonUnit worker.after
        && daemon.environment.OLLAMA_HOST == "127.0.0.1:11434"
        && daemon.environment.OLLAMA_NO_CLOUD == "1"
        && daemon.environment.OLLAMA_NUM_PARALLEL == "1"
        && ollama.version == "0.40.26"
        && daemon.serviceConfig.ExecStart == "${ollama}/bin/ollama serve"
        && limits.CPUQuota == "100%"
        && limits.MemoryMax == "12G"
        && toString limits.MemorySwapMax == "0"
        && !lib.any (lib.hasPrefix "commonplace-ocr") (
          publication.requires ++ publication.wants ++ publication.after ++ publication.bindsTo
        )
      )
    )
    && (
      !publishing
      || (
        lib.hasInfix "--notebook-socket ${intake}/intake.sock" gateway.ExecStart
        && lib.hasInfix "--notebook-authority-socket ${decision}/decision.sock" gateway.ExecStart
        && publisher.User == "commonplace-notebook"
        && publisher.RestrictAddressFamilies == [ "AF_UNIX" ]
        && lib.elem rpc publisher.SupplementaryGroups
      )
    );
in
{
  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.link-commonplace-notebook =
        assert lib.assertMsg (
          defaults.enable.default
          && defaults.destination.default == null
          && defaults.ledgerId.default == null
          && check (variant { }) false false
        ) "notebook defaults must leave the gateway without notebook authority or a publisher";
        assert lib.assertMsg (check (variant {
          inherit destination;
        }) true false) "a destination alone must prepare authority and state without enabling publication";
        assert lib.assertMsg
          (check (variant {
            inherit destination ledgerId;
          }) true true)
          "bound notebooks require isolated RPC sockets, a desktop-only OCR export and isolated native OCR services";
        assert lib.assertMsg (check
          (variant {
            inherit destination ledgerId;
            enable = false;
          })
          true
          false
        ) "rollback must retain authority and private state but remove publication and socket access";
        pkgs.runCommand "link-commonplace-notebook-check" { } "touch $out";
    };
}

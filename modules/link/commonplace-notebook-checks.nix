{
  extendModules,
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
      link = infra.flake.nixosConfigurations.link.config;
      inherit (link.systemd) services;
      inherit (infra.flake.meta.owner) username;
      desktopGroups = link.users.users.${username}.extraGroups;
      userServices = link.home-manager.users.${username}.systemd.user.services;
      gateway = services.commonplace-private-api.serviceConfig;
      publisher = services.commonplace-notebook.serviceConfig;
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
    && !(services ? commonplace-ocr)
    && (userServices ? commonplace-ocr) == publishing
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
        assert lib.assertMsg (check
          (variant {
            inherit destination ledgerId;
          })
          true
          true
        ) "bound notebooks require isolated RPC sockets, a desktop-only OCR export and a user OCR service";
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

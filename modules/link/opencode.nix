{ config, ... }:
{
  configurations.nixos.link.module.home-manager.users.${config.flake.meta.owner.username} =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      options.opencodeSystemd.package = lib.mkOption {
        type = lib.types.package;
        internal = true;
        readOnly = true;
        default = pkgs.opencode.overrideAttrs (old: {
          # Place only the shared daemon in the slice; the scope execs the
          # daemon in place with its inherited environment and native lifecycle.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace packages/cli/src/services/service-config.ts \
              --replace-fail 'command: [...selfCommand(), "serve", "--service"],' \
              'command: ["${lib.getExe' pkgs.systemd "systemd-run"}", "--user", "--scope", "--slice=ai.slice", "--quiet", "--collect", "--", ...selfCommand(), "serve", "--service"],'
          '';
        });
      };

      # Override the shared package without competing with the Honcho wrapper.
      config.programs.opencode.package = lib.mkOverride 90 config.opencodeSystemd.package;
    };
}

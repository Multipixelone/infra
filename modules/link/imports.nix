{ config, ... }:
let
  inherit (config.flake.meta.owner) username;
  cacheRoot = "/media/Data/Caches";
  cacheEnvironment = {
    # npm's cache includes npx. pnpm v11 reads its own lowercase env prefix.
    npm_config_cache = "${cacheRoot}/npm";
    pnpm_config_store_dir = "${cacheRoot}/pnpm";
  };
in
{
  configurations.nixos.link.module = {
    imports = with config.flake.modules.nixos; [
      audio-output
      efi
      gaming
    ];

    # Keep package data private on the shared mount; no age-based cleanup.
    systemd.tmpfiles.rules = [ "d ${cacheRoot} 0700 ${username} - -" ];

    home-manager.users.${username} = {
      # Keep exactly one Beets library/database: only Link gets the Beets HM
      # fragment (library config, secrets, timers, and services).
      imports = [ config.flake.modules.homeManager.beets ];

      # Cover login shells and user services without owning .npmrc.
      home.sessionVariables = cacheEnvironment;
      systemd.user.sessionVariables = cacheEnvironment;
    };
  };
}

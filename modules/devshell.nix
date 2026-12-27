{ inputs, config, ... }:
{
  tack.inputs.make-shell = {
    url = "github:nicknovitski/make-shell";
    group = "repo-tooling";
    follows.flake-compat = "flake-compat";
  };
  imports = [ inputs.make-shell.flakeModules.default ];

  perSystem = _: {
    make-shells.default.name = config.flake.meta.repo.name;

    files.file.".envrc".text = ''
      #!/usr/bin/env sh
      # shellcheck shell=bash

      # This file is generated. Do not edit by hand.
      # Regenerate with: nix run .#generate-files

      watch_file .tack/pins.toml .tack/pins.lock.json
      # direnv does not set errexit, and source_env ignores a failed return.
      nix-build .tack -A _patched -o .tack/patched >/dev/null || exit 1
      use flake
      #use flake path:. --impure

      dotenv_if_exists .env.private
      source_env_if_exists .envrc.private
    '';
  };
}

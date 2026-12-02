{ inputs, ... }:
{
  tack.inputs.direnv-instant = {
    url = "github:Mic92/direnv-instant";
    group = "repo-tooling";
    follows = {
      nixpkgs = "nixpkgs";
      flake-parts = "flake-parts";
    };
    # Upstream opens a half-height zellij split that steals focus. Open a
    # small, pinned floating pane in the bottom-right corner instead, without
    # focus; it closes itself when direnv finishes.
    patches = [ "patches/direnv-instant/zellij-float.patch" ];
  };
  flake.modules.homeManager.base = {
    # Non-blocking direnv: evaluates .envrc in a background daemon so the
    # prompt never locks up; opens a zellij pane if direnv runs long.
    # The module force-disables programs.direnv's own shell hooks.
    imports = [ inputs.direnv-instant.homeModules.direnv-instant ];
    programs = {
      direnv-instant.enable = true;
      # devenv 2.x native auto-activation for projects with a devenv.nix
      # (trust each with `devenv allow`). The nixpkgs package does not ship
      # the fish vendor snippet, so source the hook explicitly.
      fish.interactiveShellInit = ''
        devenv hook fish | source
      '';
      direnv = {
        enable = true;
        # config = { };
        stdlib = ''
          : "''${XDG_CACHE_HOME:="''${HOME}/.cache"}"
          declare -A direnv_layout_dirs
          direnv_layout_dir() {
              local hash path
              echo "''${direnv_layout_dirs[$PWD]:=$(
                  hash="$(sha1sum - <<< "$PWD" | head -c40)"
                  path="''${PWD//[^a-zA-Z0-9]/-}"
                  echo "''${XDG_CACHE_HOME}/direnv/layouts/''${hash}''${path}"
              )}"
          }
        '';
      };
      git.ignores = [
        ".direnv"
      ];
    };
  };
  flake.modules.nixos.base = {
    programs.direnv = {
      enable = true;
      # Shell hooks come from direnv-instant (Home Manager); a second
      # blocking system-wide hook would defeat it.
      enableFishIntegration = false;
      enableBashIntegration = false;
      enableZshIntegration = false;
      nix-direnv = {
        enable = true;
      };
      settings = {
      };
      direnvrcExtra = "";
    };
  };
}

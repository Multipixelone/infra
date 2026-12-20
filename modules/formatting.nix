{ inputs, ... }:
{
  imports = [ inputs.treefmt-nix.flakeModule ];
  tack.inputs.treefmt-nix = {
    url = "github:numtide/treefmt-nix";
    group = "repo-tooling";
    follows.nixpkgs = "nixpkgs";
  };

  perSystem =
    { config, ... }:
    {
      make-shells.default = {
        inputsFrom = [
          config.treefmt.build.devShell
        ];
      };
      treefmt = {
        inherit (config.flake-root) projectRootFile;
        enableDefaultExcludes = true;
        programs = {
          google-java-format = {
            enable = true;
            aospStyle = true;
          };
          prettier.enable = true;
          shellcheck.enable = true;
          shfmt.enable = true;
        };
        settings = {
          on-unmatched = "fatal";
          global.excludes = [
            ".ignore"
            "*.jpg"
            "*.png"
            "Justfile"
            "LICENSE"
            # Tack owns the resolver/lock; the inline renderer owns the manifest.
            ".tack/default.nix"
            ".tack/pins.lock.json"
            ".tack/pins.toml"
            ".tack/diffs/*"
            ".tack/patches/**"
            "*.fish"
            "**/.gitkeep"
            "**/*.key"
            "**/*.crt"
            "**/*.gitmodules"
            "**/.direnv"
            "**/node_modules/*"
            "**/*.code-workspace"
            "pkgs/firefox-addons/generated.nix"
            # Commonplace owns these frozen wire bytes, including whitespace.
            "pkgs/today/tests/fixtures/**"
            "pkgs/today/today/today.schema.json"
            # Upstream plain-text attribution has no formatter syntax.
            "modules/games/datapacks/credits.txt"
          ];
        };
      };
      pre-commit.settings.hooks.treefmt.enable = true;
    };
}

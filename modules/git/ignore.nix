{
  config,
  inputs,
  lib,
  ...
}:
{
  options.gitignore = lib.mkOption {
    type = lib.types.listOf lib.types.str;
  };

  config.gitignore = [
    "/.claude/settings.local.json"
    "/.slim/clonedeps/repos/"
    "/.slim/deepwork/"
    "/.slim/worktrees.json"
    "/.slim/worktrees/"
  ];
  config.tack.inputs = {
    github-gitignore = {
      url = "github:github/gitignore";
      type = "fetch";
      group = "repo-tooling";
    };
    ignoreBoy = {
      url = "github:Ookiiboy/ignoreBoy";
      group = "repo-tooling";
      follows.gitignore-repo = "github-gitignore";
    };
  };

  config.perSystem =
    { system, ... }:
    {
      files.file.".gitignore".source = inputs.ignoreBoy.lib.${system}.generateGitIgnore {
        # https://github.com/github/gitignore — filenames (sans extension)
        github.languages = [
          "Nix"
        ];

        # https://www.toptal.com/developers/gitignore/
        # `curl -sL https://www.toptal.com/developers/gitignore/api/list`
        gitignoreio.languages = [ ];

        extraConfig = config.gitignore |> lib.naturalSort |> lib.concatLines;
      };

      treefmt.settings.global.excludes = [ "*/.gitignore" ];
    };
}

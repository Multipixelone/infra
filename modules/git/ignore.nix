{ config, lib, ... }:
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

  config.perSystem = {
    files.file.".gitignore".text =
      # Keep the template LF-only for Git hooks while preserving the macOS CR patterns.
      builtins.replaceStrings [ "@CR@" ] [ "\r" ] (builtins.readFile ./ignore.template)
      + (config.gitignore |> lib.naturalSort |> lib.concatLines)
      + "\n";

    treefmt.settings.global.excludes = [
      "*/.gitignore"
      "modules/git/ignore.template"
    ];
  };
}

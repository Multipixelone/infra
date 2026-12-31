{ config, lib, ... }:
{
  flake.modules.homeManager.shell.programs.git = {
    settings = {
      core = {
        editor = "hx";
        whitespace = "cr-at-eol";
      };
      user = {
        email = config.flake.meta.owner.email;
        name = config.flake.meta.accounts.github.username;
      };
      init.defaultBranch = "main";
      merge.conflictStyle = lib.mkDefault "zdiff3";
      diff = {
        algorithm = "histogram";
        colorMoved = "default";
      };
      pull.rebase = true;
      push = {
        default = "current";
        autoSetupRemote = true;
        followTags = true;
      };
      fetch = {
        prune = true;
        fsckObjects = true;
        writeCommitGraph = true;
      };
      receive.fsckObjects = true;
      transfer.fsckObjects = true;
      commit.verbose = true;
      branch.sort = "-committerdate";
      tag.sort = "taggerdate";
    };
  };
}

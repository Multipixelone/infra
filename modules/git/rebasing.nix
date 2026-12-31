{
  flake.modules.homeManager.shell = {
    programs.git.settings.rebase = {
      autoSquash = true;
      autoStash = true;
      instructionFormat = "%d %s";
      updateRefs = true;
    };
  };
}

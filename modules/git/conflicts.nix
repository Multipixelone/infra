{
  flake.modules.homeManager.shell = {
    programs = {
      mergiraf.enableGitIntegration = true;
      git = {
        settings = {
          rerere.enabled = true;
        };
      };
      mergiraf.enable = true;
    };
  };
}

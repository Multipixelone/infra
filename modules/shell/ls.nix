{
  flake.modules.homeManager.shell = hmArgs: {
    programs = {
      zoxide.enable = true;
      dircolors = {
        enable = true;
      };
      eza = {
        inherit (hmArgs.config.home.shell) enableFishIntegration;
        enable = true;
        git = true;
        icons = "auto";
        extraOptions = [
          "--color=auto"
        ];
      };
    };
  };
}

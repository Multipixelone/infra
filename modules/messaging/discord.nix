{
  inputs,
  ...
}:
{
  tack.inputs.nixcord = {
    url = "git+https://github.com/FlameFlag/nixcord.git";
    group = "chat-clients";
  };
  nixpkgs.config.allowUnfreePackages = [ "discord" ];
  flake.modules.homeManager.gui = {
    imports = [
      inputs.nixcord.homeModules.nixcord
    ];
    # Stylix still reads the legacy Equicord toggle. Use the Catppuccin theme below.
    stylix.targets.nixcord.enable = false;
    programs.nixcord = {
      enable = true;
      discord.electron = {
        enable = true;
        clientMod = "equicord";
      };
      config = {
        frameless = true;
        themeLinks = [
          "https://catppuccin.github.io/discord/dist/catppuccin-mocha-mauve.theme.css"
        ];
        plugins = {
          petpet.enable = true;
          readAllNotificationsButton.enable = true;
          spotifyCrack.enable = true;
          whoReacted.enable = true;
          webScreenShareFixes.enable = true;
          questify.enable = true;
        };
      };
    };
  };
}

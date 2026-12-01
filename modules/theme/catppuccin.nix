{
  inputs,
  ...
}:
{
  tack.inputs.catppuccin = {
    url = "github:catppuccin/nix";
    group = "look-and-feel";
  };
  flake.modules.homeManager.base = {
    imports = [
      inputs.catppuccin.homeModules.catppuccin
    ];
    catppuccin = {
      enable = true;
      autoEnable = true;
      flavor = "mocha";
      accent = "mauve";
      fish.enable = true;
      # these need IFD, so I disable
      bottom.enable = false;
      starship.enable = false;
      fzf.enable = false;
      hyprland.enable = false;
    };
  };
  flake.modules.homeManager.gui = {
    catppuccin = {
      mangohud.enable = false;
      lazygit.enable = true;
      # these need IFD, so I disable
      firefox.enable = false;
      anki.enable = false;
    };
  };
}

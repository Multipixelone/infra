{
  tack.inputs = {
    hyprland = {
      url = "github:hyprwm/hyprland";
      group = "hyprland-stack";
    };
    hyprland-plugins = {
      url = "github:hyprwm/hyprland-plugins";
      follows.hyprland = "hyprland";
      group = "hyprland-stack";
    };
    hyprlock = {
      url = "github:hyprwm/hyprlock";
      follows = {
        hyprgraphics = "hyprland/hyprgraphics";
        hyprlang = "hyprland/hyprlang";
        hyprutils = "hyprland/hyprutils";
        nixpkgs = "hyprland/nixpkgs";
        systems = "hyprland/systems";
      };
      group = "hyprland-stack";
    };
    hyprpaper = {
      url = "github:hyprwm/hyprpaper";
      follows = {
        hyprgraphics = "hyprland/hyprgraphics";
        hyprlang = "hyprland/hyprlang";
        hyprutils = "hyprland/hyprutils";
        nixpkgs = "hyprland/nixpkgs";
        systems = "hyprland/systems";
      };
      group = "hyprland-stack";
    };
    hypridle = {
      url = "github:hyprwm/hypridle";
      follows = {
        hyprlang = "hyprland/hyprlang";
        hyprutils = "hyprland/hyprutils";
        nixpkgs = "hyprland/nixpkgs";
        systems = "hyprland/systems";
      };
      group = "hyprland-stack";
    };
  };
}

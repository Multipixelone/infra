{
  tack.inputs = {
    hyprland = {
      url = "github:hyprwm/hyprland";
      group = "hyprland-stack";
      exclude_follow = [ "*" ];
    };
    hyprland-plugins = {
      url = "github:hyprwm/hyprland-plugins";
      follows.hyprland = "hyprland";
      group = "hyprland-stack";
      exclude_follow = [ "*" ];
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
      exclude_follow = [ "*" ];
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
      exclude_follow = [ "*" ];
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
      exclude_follow = [ "*" ];
    };
  };
}

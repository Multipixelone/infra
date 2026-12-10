_:
let
  main = builtins.fetchurl {
    name = "wallpaper-14nh77xn8x58693y2na5askm6612xqbll2kr6237y8pjr1jc24xp.png";
    url = "https://drive.usercontent.google.com/download?id=1OrRpU17DU78sIh--SNOVI6sl4BxE06Zi";
    sha256 = "14nh77xn8x58693y2na5askm6612xqbll2kr6237y8pjr1jc24xp";
  };
  side = builtins.fetchurl {
    name = "wallpaper-05jbbil1zk8pj09y52yhmn5b2np2fqnd4jwx49zw1h7pfyr7zsc8.png";
    url = "https://blusky.s3.us-west-2.amazonaws.com/SU_SKY.PNG";
    sha256 = "05jbbil1zk8pj09y52yhmn5b2np2fqnd4jwx49zw1h7pfyr7zsc8";
  };
in
{
  # Noctalia draws the wallpaper. `default.path` covers every output without
  # an entry under `monitors`, so hotplugged outputs (e.g. Sunshine's virtual
  # display) get the main wallpaper. Picking one in the Noctalia UI writes
  # ~/.local/state/noctalia/settings.toml, which overrides these.
  configurations.nixos.link.module = {
    home-manager.users.tunnel =
      { lib, ... }:
      {
        services.awww.enable = lib.mkForce false;
        programs.noctalia.settings.wallpaper = {
          default.path = "${main}";
          monitors.DP-3.path = "${side}";
        };
      };
  };
}
